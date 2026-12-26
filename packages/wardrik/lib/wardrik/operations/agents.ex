defmodule Wardrik.Operations.Agents do
  @moduledoc false

  alias Wardrik.Definitions
  alias Wardrik.EventLog.Cursor
  alias Wardrik.EventLog.Encoder.Value
  alias Wardrik.EventLog.Runs
  alias Wardrik.Operations.Agent
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Lifecycle
  alias Wardrik.Operations.Privacy
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Operations.Visible
  alias Wardrik.Resolution
  alias Wardrik.Scope

  @doc "Lists the agents, each once. `conversations.list` lists their conversations."
  @spec list(Scope.t(), map()) :: {:ok, map()} | {:error, Wardrik.Error.t()}
  def list(scope, input) do
    with {:ok, agents, next} <- Visible.page(scope, input),
         do:
           {:ok, %{"agents" => Snapshot.summarize_agents(scope.wardrik, agents), "next" => next}}
  end

  @doc """
  Cancels what each agent and conversation is doing. Returns those with anything cancelled.
  """
  @spec cancel(Scope.t(), map()) :: {:ok, map()}
  def cancel(scope, input) do
    cancelled =
      for {agent, _conversation} = key <- Visible.keys(scope, input),
          Agent.cancel_current(scope, key, Running.whereis(scope.wardrik, key)),
          uniq: true,
          do: agent

    {:ok, %{"cancelled" => cancelled}}
  end

  @doc """
  Forgets each agent. Returns those forgotten, kept as declared, and failed.
  """
  @spec forget(Scope.t(), map()) :: {:ok, map()}
  def forget(scope, input) do
    {kept, covered} =
      scope
      |> Visible.agents(input)
      |> Enum.split_with(&Wardrik.Declarations.declared?(scope.wardrik, &1))

    {forgotten, failed} =
      covered
      |> Enum.map(&{&1, Lifecycle.forget_agent(scope.wardrik, &1)})
      |> Enum.split_with(fn {_id, outcome} -> outcome == :ok end)

    Enum.each(forgotten, fn {id, :ok} ->
      Changes.record(scope, type: "agent.forgotten", agent: id)
    end)

    {:ok,
     %{
       "forgotten" => Enum.map(forgotten, fn {id, :ok} -> id end),
       "kept" => Enum.map(kept, &%{"id" => &1, "why" => "declared by a file"}),
       "failed" =>
         Enum.map(failed, fn {id, {:error, error}} -> %{"id" => id, "why" => error.message} end)
     }}
  end

  @doc """
  Lists the calls the agents wait on a person for. Each names the `"run"` it's part of, `"since"`
  when the run has waited, and who `"asked"`: whoever sent the message the run answers. A call in
  a private conversation shows to its participants, and to whoever may decide it, without the
  conversation's title.
  """
  @spec interrupts(Scope.t(), map()) :: {:ok, map()}
  def interrupts(scope, input) do
    waiting = list_waiting(scope, input)
    names = read_names(scope.wardrik, waiting)

    interrupts =
      for {{id, _conversation} = key, parked} <- waiting,
          askers = find_askers(scope.wardrik, key),
          agent = Value.put(%{"id" => id}, "display_name", names[id]),
          run <- parked,
          interrupt <- run["interrupts"],
          do: describe_interrupt(scope, {key, agent}, {run, interrupt, askers})

    {:ok, %{"interrupts" => interrupts}}
  end

  defp list_waiting(%Scope{wardrik: wardrik} = scope, input) do
    keys = Visible.keys(scope, input)

    activities =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.activities(keys)

    for key <- keys,
        parked = Snapshot.list_parked(activities[key]),
        parked != [],
        Privacy.sees_calls?(scope, key),
        do: {key, parked}
  end

  defp read_names(wardrik, waiting) do
    ids = for {{id, _conversation}, _parked} <- waiting, uniq: true, do: id
    definitions = Definitions.fetch_many(wardrik, ids)
    Resolution.read_display_names(wardrik, definitions)
  end

  defp find_askers(wardrik, key) do
    {runs, _cursor} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.view(key, Runs)

    runs
    |> Runs.runs()
    |> Map.new(&{&1.id, &1.source})
  end

  defp describe_interrupt(scope, {{_id, conversation} = key, agent}, {run, interrupt, askers}) do
    %{"agent" => agent, "interrupt" => interrupt}
    |> Snapshot.conversation(conversation)
    |> Conversations.put_title(scope, key)
    |> Value.put("run", run["run"])
    |> Value.put("since", run["since"])
    |> Value.put("asked", askers[run["run"]])
  end

  @doc "Returns a page of the agents' events."
  @spec events(Scope.t(), map()) :: {:ok, map()} | {:error, Wardrik.Error.t()}
  def events(scope, input) do
    with {:ok, opts} <- Snapshot.paging(input),
         {:ok, page} <- Snapshot.page(scope, Visible.logs(input), opts) do
      visible = Visible.filter_agents(scope, input, Enum.map(page.events, &Visible.agent_id/1))

      events =
        page.events
        |> Enum.filter(fn event ->
          Visible.agent_id(event) in visible and Snapshot.typed?(event, input["types"])
        end)
        |> Privacy.filter_events(scope)

      {:ok, %{"events" => events, "next" => visible_cursor(scope, input, page.next)}}
    end
  end

  @doc "Returns the cursor at the end of the agents' logs."
  @spec head(Scope.t(), map()) :: {:ok, map()}
  def head(scope, input) do
    events = Wardrik.events(scope.wardrik)
    cursor = Wardrik.EventLog.head(events, Visible.logs(input))
    {:ok, %{"cursor" => visible_cursor(scope, input, cursor)}}
  end

  @doc "Streams the agents' events as `{event, cursor}`, following new events."
  @spec stream(Scope.t(), map()) :: {:ok, Enumerable.t()} | {:error, Wardrik.Error.t()}
  def stream(scope, input) do
    visible? = &Visible.visible?(scope, input, &1)
    opts = [after: input["after"], types: input["types"] || :all]

    with {:ok, stream} <- Snapshot.stream(scope, Visible.logs(input), opts) do
      {:ok,
       stream
       |> Stream.filter(fn {event, _cursor} ->
         agent = Visible.agent_id(event)
         visible?.(agent)
       end)
       |> Privacy.filter_stream(scope, fn {event, _cursor} -> event end)
       |> Stream.map(fn {event, cursor} -> {event, encode(cursor, visible?)} end)}
    end
  end

  defp visible_cursor(scope, input, text) do
    {:ok, cursor} = Cursor.decode(text)
    agents = for {{agent, _conversation}, _sequence} <- cursor, do: agent
    visible = Visible.filter_agents(scope, input, agents)
    encode(cursor, &(&1 in visible))
  end

  defp encode(cursor, visible?),
    do:
      cursor
      |> Map.filter(fn {{agent, _conversation}, _sequence} -> visible?.(agent) end)
      |> Cursor.encode()
end
