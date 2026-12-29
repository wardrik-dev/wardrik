defmodule Wardrik.Delegation do
  @moduledoc """
  Sends an agent's answer back to the agent that asked it with `agent_ask`.

  `agent_ask` is one of the `Wardrik.AgentTools`, which let one agent work with others. [Define
  agents](definitions.md) shows how an agent gets its tools.

      From agent agt_reconciler:
      In answer to your message msg_x1:
      Two deposits match no invoice: …

    * The answer arrives as a new message once the run completes, fails, is cancelled or runs out
      of time.
    * It's sent for the answering agent's principal, with actor `{:agent, id}`.
    * It carries the answering conversation's labels.
    * Questions are kept in the store until they're answered, so answers survive a restart.
    * If the asking agent can't take the answer yet, for example while it starts, delegation tries
      again after a wait that doubles from a second up to a minute.
    * If a node stops during the run that answers a question, the agent runs the question again
      elsewhere, and that run answers it.
    * Each node answers for the runs that start and end on that node. The event log hands the
      node's run events to its delegation process through a `Wardrik.Sink`, so the work grows with
      the runs on the node and not with every event in the cluster. The process reads the
      questions for all the run events it has waiting in one store read.
  """

  use GenServer

  alias Wardrik.Context
  alias Wardrik.Event
  alias Wardrik.EventLog.Cursor
  alias Wardrik.Operations.Running
  alias Wardrik.Principal

  require Logger

  @batch 500
  @first_wait :timer.seconds(1)
  @last_wait :timer.minutes(1)

  @ends ~w(wardrik.run.completed wardrik.run.failed wardrik.run.cancelled
           wardrik.run.deadline_exceeded)

  @doc "Starts delegation."
  @spec start_link(Wardrik.t()) :: GenServer.on_start()
  def start_link(wardrik), do: GenServer.start_link(__MODULE__, wardrik, name: name(wardrik.name))

  @doc false
  @spec sink(atom()) :: {module(), keyword()}
  def sink(name),
    do: {Wardrik.Sink.Cast, server: name(name), types: ["wardrik.run.started" | @ends]}

  @doc "Returns the process name of the delegation of the Wardrik instance named `name`."
  @spec name(atom()) :: atom()
  def name(name), do: Module.concat(name, Delegation)

  @doc """
  Records that `:asker`, an `{agent, conversation}` pair, sent `:agent` the `:message`.
  The record keeps the end of the agent's log, so a restart reads the log only from where the
  question was asked.

      :ok =
        Wardrik.Delegation.record_ask(MyApp.AgentRuntime,
          asker: {"agt_ops", nil},
          agent: "agt_reconciler",
          message: "msg_x1"
        )
  """
  @spec record_ask(atom() | Wardrik.t(),
          asker: Running.key(),
          agent: String.t(),
          message: String.t()
        ) :: :ok
  def record_ask(instance, args) do
    {agent, conversation} = Keyword.fetch!(args, :asker)
    log = {Keyword.fetch!(args, :agent), nil}
    wardrik = Wardrik.Instance.fetch!(instance)

    after_cursor =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.head([log])

    asker = %{"agent" => agent, "conversation" => conversation, "after" => after_cursor}
    key = key("asked", log, Keyword.fetch!(args, :message))
    store = store(wardrik)
    {:ok, _vsn} = Wardrik.Store.put(store, key, asker)
    :ok
  end

  @doc """
  Deletes the record of a question that `record_ask/2` recorded and that was never sent, such as
  when `:agent` doesn't exist.

      :ok = Wardrik.Delegation.delete_ask(MyApp.AgentRuntime, agent: "agt_reconciler", message: "msg_x1")
  """
  @spec delete_ask(atom() | Wardrik.t(), agent: String.t(), message: String.t()) ::
          :ok | {:error, term()}
  def delete_ask(instance, args) do
    log = {Keyword.fetch!(args, :agent), nil}
    key = key("asked", log, Keyword.fetch!(args, :message))

    instance
    |> Wardrik.Instance.fetch!()
    |> store()
    |> Wardrik.Store.delete(key)
  end

  @doc """
  Deletes the questions the agent `id` was asked and hasn't answered, for example when it's
  forgotten. No answer is sent for them.
  """
  @spec delete_agent(Wardrik.t(), String.t()) :: :ok | {:error, term()}
  def delete_agent(wardrik, id) do
    store = store(wardrik)
    agent = URI.encode_www_form(id)

    deleted =
      for kind <- ["asked", "runs"],
          key <- Wardrik.Store.keys(store, "delegation/#{kind}/#{agent}/"),
          do: Wardrik.Store.delete(store, key)

    Enum.find(deleted, :ok, &match?({:error, _reason}, &1))
  end

  @impl GenServer
  def init(wardrik),
    do: {:ok, %{wardrik: wardrik, wait: @first_wait, retry: false}, {:continue, :catch_up}}

  @impl GenServer
  def handle_continue(:catch_up, state), do: {:noreply, catch_up_all(state)}

  @impl GenServer
  def handle_cast({:event, %Event{} = event}, state) do
    events = take_queued([event], @batch)
    result = see(state.wardrik, events)
    {:noreply, plan(state, result)}
  end

  @impl GenServer
  def handle_info(:retry, state), do: {:noreply, catch_up_all(%{state | retry: false})}

  defp catch_up_all(state) do
    result =
      state.wardrik
      |> pending()
      |> Enum.map(fn {log, cursor} -> catch_up(state.wardrik, log, cursor) end)
      |> combine()

    plan(state, result)
  end

  defp plan(state, :none), do: state
  defp plan(state, :sent), do: %{state | wait: @first_wait}
  defp plan(%{retry: true} = state, :kept), do: state

  defp plan(state, :kept) do
    Process.send_after(self(), :retry, state.wait)
    %{state | retry: true, wait: min(state.wait * 2, @last_wait)}
  end

  defp combine(results), do: Enum.find([:kept, :sent], :none, &(&1 in results))

  defp take_queued(events, 0), do: Enum.reverse(events)

  defp take_queued(events, left) do
    receive do
      {:"$gen_cast", {:event, %Event{} = event}} -> take_queued([event | events], left - 1)
    after
      0 -> Enum.reverse(events)
    end
  end

  defp see(wardrik, events) do
    store = store(wardrik)

    events
    |> Enum.flat_map(&list_asked/1)
    |> take(store)

    events
    |> Enum.flat_map(&list_ended/1)
    |> answer(wardrik, store)
  end

  defp list_asked(%Event{type: "wardrik.run.started", data: %{"run" => run}} = event) do
    log = {event.agent, event.conversation}

    for id <- Map.get(run, "message_ids", []),
        do: {key("asked", log, id), {key("runs", log, run["id"]), id}}
  end

  defp list_asked(_event), do: []

  defp list_ended(%Event{type: type, data: %{"run" => %{"id" => run}}} = event)
       when type in @ends do
    log = {event.agent, event.conversation}
    [{key("runs", log, run), {log, event}}]
  end

  defp list_ended(_event), do: []

  defp describe(%Event{type: "wardrik.run.completed", data: data}),
    do: "#{Wardrik.Reply.text(data["messages"])}"

  defp describe(%Event{type: "wardrik.run.failed", data: data}),
    do: "It couldn't answer: #{data["error"]["message"]}"

  defp describe(%Event{type: "wardrik.run.cancelled"}), do: "It stopped before it answered."

  defp describe(%Event{type: "wardrik.run.deadline_exceeded"}),
    do: "It ran out of time before it answered."

  defp pending(wardrik) do
    store = store(wardrik)
    runs = list_waiting(store, "runs", & &1["asker"])

    store
    |> list_waiting("asked", & &1)
    |> Enum.concat(runs)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {log, sequences} -> {log, Cursor.encode(%{log => Enum.min(sequences)})} end)
  end

  defp list_waiting(store, kind, read_asker) do
    prefix = "delegation/#{kind}/"

    for {key, record, _vsn} <- Wardrik.Store.entries(store, prefix),
        log = log(String.replace_prefix(key, prefix, "")),
        do: {log, read_sequence(log, read_asker.(record))}
  end

  defp read_sequence(log, %{"after" => text}) do
    {:ok, cursor} = Cursor.decode(text)
    Map.get(cursor, log, 0)
  end

  defp read_sequence(_log, _asked_before_cursors), do: 0

  # Each key holds the log's agent and conversation, and the ID, each URL-encoded on its own.
  defp key(kind, log, id), do: prefix(kind, log) <> URI.encode_www_form(id)

  defp prefix(kind, {agent, conversation}) do
    [agent, conversation]
    |> Enum.reject(&is_nil/1)
    |> Enum.map_join("/", &URI.encode_www_form/1)
    |> then(&"delegation/#{kind}/#{&1}/")
  end

  defp log(key) do
    segments =
      key
      |> String.split("/")
      |> Enum.map(&URI.decode_www_form/1)

    case segments do
      [agent, _id] -> {agent, nil}
      [agent, conversation, _id] -> {agent, conversation}
    end
  end

  defp catch_up(wardrik, log, cursor) do
    {:ok, %{events: events, next: next}} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.page([log], after: cursor, limit: 500)

    result =
      events
      |> Enum.map(&Event.from_json/1)
      |> then(&see(wardrik, &1))

    case events do
      [] -> result
      _more -> combine([result, catch_up(wardrik, log, next)])
    end
  end

  defp take([], _store), do: :ok

  defp take(asked, store) do
    found =
      asked
      |> Enum.map(&elem(&1, 0))
      |> then(&Wardrik.Store.lookup_many(store, &1))

    for {key, {runs, id}} <- asked, Map.has_key?(found, key) do
      {asker, _vsn} = Map.fetch!(found, key)
      {:ok, _vsn} = Wardrik.Store.put(store, runs, %{"asker" => asker, "message" => id})
    end

    :ok
  end

  defp answer([], _wardrik, _store), do: :none

  defp answer(ended, wardrik, store) do
    found =
      ended
      |> Enum.map(&elem(&1, 0))
      |> then(&Wardrik.Store.lookup_many(store, &1))

    results =
      for {key, {log, event}} <- ended, Map.has_key?(found, key) do
        {%{"message" => id} = record, _vsn} = Map.fetch!(found, key)

        wardrik
        |> send_answer(log, record, event)
        |> settle(store, log, id)
      end

    combine(results)
  end

  defp settle(:kept, _store, _log, _id), do: :kept

  defp settle(result, store, log, id) do
    :ok = delete_runs(store, log, id)
    :ok = Wardrik.Store.delete(store, key("asked", log, id))
    result
  end

  defp delete_runs(store, log, id) do
    deleted =
      for {key, %{"message" => ^id}, _vsn} <- Wardrik.Store.entries(store, prefix("runs", log)),
          do: Wardrik.Store.delete(store, key)

    Enum.find(deleted, :ok, &match?({:error, _reason}, &1))
  end

  defp send_answer(wardrik, log, %{"asker" => asker, "message" => id}, event) do
    {from, _conversation} = log
    text = "From agent #{from}:\nIn answer to your message #{id}:\n#{describe(event)}"

    input =
      asker
      |> Map.take(["agent", "conversation"])
      |> Map.reject(&(elem(&1, 1) == nil))
      |> Map.merge(%{"content" => text, "id" => "answer_" <> id})

    case scope(wardrik, log, from) do
      {:ok, scope} ->
        scope
        |> Wardrik.run("agent.ask", input)
        |> report_sent(from, asker["agent"])

      :error ->
        :dropped
    end
  end

  defp report_sent({:ok, _message}, _from, _to), do: :sent

  defp report_sent({:error, %Wardrik.Error{type: :unavailable} = error}, from, to) do
    Logger.warning(
      "#{from} couldn't send its answer to #{to} yet, and tries again: #{Exception.message(error)}"
    )

    :kept
  end

  defp report_sent({:error, error}, from, to) do
    Logger.warning("#{from} couldn't send its answer to #{to}: #{Exception.message(error)}")
    :dropped
  end

  defp scope(wardrik, log, from) do
    case Wardrik.Resolver.resolve_current(wardrik, from) do
      {:ok, %Wardrik.Resolved{principal: %Principal{} = principal}} ->
        scope = Wardrik.as(wardrik.name, principal, actor: {:agent, from})
        {:ok, %{scope | labels: conversation_labels(wardrik, log)}}

      _none ->
        Logger.warning("#{from} acts for no one, so its answer isn't sent.")
        :error
    end
  end

  @doc """
  Returns the labels of the conversation `log` (`{agent, conversation}`), or `["outside"]` when
  it isn't running, so what it sends is never trusted more than it was.
  """
  @spec conversation_labels(Wardrik.t(), Running.key()) :: [String.t()]
  def conversation_labels(wardrik, log) do
    case Running.whereis(wardrik, log) do
      nil ->
        ["outside"]

      pid ->
        pid
        |> WardrikCore.history()
        |> Context.labels()
    end
  end

  defp store(%Wardrik{store: store}), do: Wardrik.Store.scope(store, "wardrik")
end
