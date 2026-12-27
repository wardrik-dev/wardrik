defmodule Wardrik.Operations.Deployment do
  @moduledoc false

  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Reason

  @doc "Returns a page of the deployment's audit."
  @spec audit(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def audit(scope, input) do
    with {:ok, opts} <- page_audit(input) do
      %{events: events, next: next} =
        scope.wardrik
        |> Wardrik.events()
        |> Wardrik.EventLog.audit([{:limit, input["limit"] || 100} | opts])

      {:ok, %{"events" => events, "next" => next}}
    end
  end

  defp page_audit(%{"order" => "newest", "starting_after" => _after}) do
    why = "Newest first reads before a sequence number, not after one. Use ending_before."
    {:error, Error.new(:invalid_request, why)}
  end

  defp page_audit(%{"order" => "newest"} = input),
    do: {:ok, [order: :newest, before: input["ending_before"]]}

  defp page_audit(%{"ending_before" => _before}) do
    why = "ending_before reads newest first; set order to newest."
    {:error, Error.new(:invalid_request, why)}
  end

  defp page_audit(input), do: {:ok, [after: input["starting_after"] || 0]}

  @doc """
  Reloads declarations, updates running agents to their definitions, and reconciles servers and
  triggers. Returns the node, and a line for each problem.
  """
  @spec reload(Wardrik.Scope.t(), map()) :: {:ok, map()}
  def reload(%Wardrik.Scope{wardrik: wardrik} = scope, input) do
    problems = Wardrik.Declarations.reload(wardrik)
    named = input["agents"]

    _failed = Wardrik.Resolution.refresh(wardrik, named || :all)

    mcp = Wardrik.mcp(wardrik)
    :ok = Wardrik.MCP.reconcile(mcp)
    triggers = Wardrik.triggers(wardrik)
    :ok = Wardrik.Triggers.reconcile(triggers)
    :ok = Wardrik.Workers.Endpoint.list_again(wardrik)

    here = to_string(node())

    Changes.record_deployment(scope,
      type: "agents.reloaded",
      subject: "deployment",
      data: %{"nodes" => [here]}
    )

    {:ok, %{"reloaded" => [here], "problems" => problems}}
  end

  @doc """
  Lists the nodes, with how many agents run on each, how many of those are running, idle or
  parked, and how many sleep.
  """
  @spec nodes(Wardrik.Scope.t(), map()) :: {:ok, map()}
  def nodes(%Wardrik.Scope{wardrik: wardrik}, _input) do
    agents = Wardrik.agents(wardrik)

    placements =
      agents
      |> WardrikCore.placements()
      |> Map.values()

    counts = Enum.frequencies(placements)

    nodes =
      for name <- WardrikCore.nodes(agents),
          do: %{"name" => name, "agents" => Map.get(counts, name, 0)}

    events = Wardrik.events(wardrik)

    keys = for {key, _pid} <- WardrikCore.running(agents), do: key

    states =
      events
      |> Wardrik.EventLog.activities(keys)
      |> Enum.frequencies_by(fn {_key, activity} -> Snapshot.status(activity) end)

    {:ok,
     %{
       "nodes" => nodes,
       "running" => Map.get(states, "running", 0),
       "idle" => Map.get(states, "idle", 0),
       "parked" => Map.get(states, "parked", 0),
       "asleep" => Map.get(counts, nil, 0)
     }}
  end

  @doc """
  Returns what the deployment is doing: whether an agent is busy, since when what the running
  agents do last changed, and when work is next due. Work is due when a trigger runs next, and
  when an agent waiting on a person stops waiting.
  """
  @spec activity(Wardrik.Scope.t(), map()) :: {:ok, map()}
  def activity(%Wardrik.Scope{wardrik: wardrik}, _input) do
    running = running(wardrik)
    activities = Enum.map(running, &elem(&1, 1))
    changes = Enum.map(activities, &since/1)
    due = due(wardrik, running)

    {:ok,
     %{
       "busy" => Enum.any?(activities, &busy?/1),
       "since" => latest(changes),
       "next_at" => earliest(due)
     }}
  end

  defp running(wardrik) do
    agents = Wardrik.agents(wardrik)
    events = Wardrik.events(wardrik)
    running = WardrikCore.running(agents)
    activities = Wardrik.EventLog.activities(events, Enum.map(running, &elem(&1, 0)))

    for {key, pid} <- running, do: {pid, Map.fetch!(activities, key)}
  end

  defp busy?(%{"pending" => pending}) when pending > 0, do: true
  defp busy?(activity), do: Snapshot.status(activity) == "running"

  defp since(%{"since" => since}) do
    {:ok, at, _offset} = DateTime.from_iso8601(since)
    at
  end

  defp due(wardrik, running) do
    expiries =
      for {pid, activity} <- running,
          Snapshot.status(activity) == "parked",
          do: WardrikCore.expires_at(pid)

    triggers = Wardrik.triggers(wardrik)
    Enum.reject([Wardrik.Triggers.next_at(triggers) | expiries], &is_nil/1)
  end

  defp latest(times) do
    times
    |> Enum.max(DateTime, fn -> nil end)
    |> iso8601()
  end

  defp earliest(times) do
    times
    |> Enum.min(DateTime, fn -> nil end)
    |> iso8601()
  end

  defp iso8601(nil), do: nil
  defp iso8601(at), do: DateTime.to_iso8601(at)

  @doc "Moves an agent to another node."
  @spec move(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def move(%Wardrik.Scope{wardrik: wardrik} = scope, %{"node" => node} = input) do
    key = Running.key(input)
    id = Running.describe(key)

    agents = Wardrik.agents(wardrik)

    case WardrikCore.move(agents, key, to: node) do
      {:ok, _pid} ->
        Changes.record(scope, type: "agent.moved", agent: key, data: %{"node" => node})
        {:ok, %{"agent" => Snapshot.summary(wardrik, key)}}

      {:error, :not_found} ->
        {:error, Error.new(:not_found, "There's no agent #{id}.")}

      {:error, :no_such_node} ->
        {:error, Error.new(:invalid_request, "There's no node #{node} in the cluster.")}

      {:error, reason} ->
        {:error, Error.new(:unavailable, "#{id} didn't move: #{Reason.message(reason)}")}
    end
  end
end
