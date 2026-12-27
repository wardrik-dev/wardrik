defmodule Wardrik.Delegation do
  @moduledoc """
  Sends an agent's answer back to the agent that asked it with `agent_ask`.

      From agent agt_reconciler:
      In answer to your message msg_x1:
      Two deposits match no invoice: …

    * The answer arrives as a new message once the run completes, fails, is cancelled or runs out
      of time.
    * It's sent for the answering agent's principal, with actor `{:agent, id}`.
    * It carries the answering conversation's labels.
    * Questions are kept in the store until they're answered, so answers survive a restart. If a
      node stops during the run that answers a question, the agent runs the question again
      elsewhere, and that run answers it.
    * Each node answers for the runs that start and end on that node. The event log hands the
      node's run events to its delegation process through a `Wardrik.Sink`, so the work grows with
      the runs on the node and not with every event in the cluster. The process reads the
      questions for all the run events it has waiting in one store read.
  """

  use GenServer

  alias Wardrik.Context
  alias Wardrik.Event
  alias Wardrik.Operations.Running
  alias Wardrik.Principal

  require Logger

  @batch 500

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
  Records that `:asker`, as `{agent, conversation}`, sent `:agent` the `:message`.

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
    asker = %{"agent" => agent, "conversation" => conversation}
    wardrik = Wardrik.Instance.fetch!(instance)
    key = key("asked", log, Keyword.fetch!(args, :message))
    store = store(wardrik)
    {:ok, _vsn} = Wardrik.Store.put(store, key, asker)
    :ok
  end

  @doc """
  Deletes the questions the agent `id` was asked and hasn't answered, as when it's forgotten. No
  answer is sent for them.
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
  def init(wardrik), do: {:ok, wardrik, {:continue, :catch_up}}

  @impl GenServer
  def handle_continue(:catch_up, wardrik) do
    wardrik
    |> pending()
    |> Enum.each(&catch_up(wardrik, &1))

    {:noreply, wardrik}
  end

  @impl GenServer
  def handle_cast({:event, %Event{} = event}, wardrik) do
    see(wardrik, take_queued([event], @batch))
    {:noreply, wardrik}
  end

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

    for prefix <- ["delegation/asked/", "delegation/runs/"],
        key <- Wardrik.Store.keys(store, prefix),
        uniq: true,
        do: log(String.replace_prefix(key, prefix, ""))
  end

  # Each key holds the log's agent and conversation, and the ID, each URL-encoded on its own.
  defp key(kind, {agent, conversation}, id) do
    [agent, conversation, id]
    |> Enum.reject(&is_nil/1)
    |> Enum.map_join("/", &URI.encode_www_form/1)
    |> then(&"delegation/#{kind}/#{&1}")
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

  defp catch_up(wardrik, log, cursor \\ nil) do
    {:ok, %{events: events, next: next}} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.page([log], after: cursor, limit: 500)

    events
    |> Enum.map(&Event.from_json/1)
    |> then(&see(wardrik, &1))

    if events != [], do: catch_up(wardrik, log, next)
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

  defp answer([], _wardrik, _store), do: :ok

  defp answer(ended, wardrik, store) do
    found =
      ended
      |> Enum.map(&elem(&1, 0))
      |> then(&Wardrik.Store.lookup_many(store, &1))

    for {key, {log, event}} <- ended, Map.has_key?(found, key) do
      {%{"message" => id} = record, _vsn} = Map.fetch!(found, key)
      send_answer(wardrik, log, record, event)
      :ok = Wardrik.Store.delete(store, key)
      :ok = Wardrik.Store.delete(store, key("asked", log, id))
    end

    :ok
  end

  defp send_answer(wardrik, log, %{"asker" => asker, "message" => id}, event) do
    {from, _conversation} = log
    text = "From agent #{from}:\nIn answer to your message #{id}:\n#{describe(event)}"

    input =
      asker
      |> Map.reject(&(elem(&1, 1) == nil))
      |> Map.merge(%{"content" => text, "id" => "answer_" <> id})

    with {:ok, scope} <- scope(wardrik, log, from),
         {:error, error} <- Wardrik.run(scope, "agent.ask", input) do
      Logger.warning(
        "#{from} couldn't send its answer to #{asker["agent"]}: #{Exception.message(error)}"
      )
    end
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
