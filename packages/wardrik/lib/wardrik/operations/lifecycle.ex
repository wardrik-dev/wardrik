defmodule Wardrik.Operations.Lifecycle do
  @moduledoc false

  alias Wardrik.Definition
  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Operations.Agent
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Reason
  alias Wardrik.Scope

  @doc """
  Defines an agent. Starts it, or reconfigures it if it's running.

  Each of its saved states this release can't read is started over first, and the answer's
  `"reset"` says which and why.
  """
  @spec define(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def define(%Scope{wardrik: wardrik} = scope, %{"agent" => id} = input) do
    definition =
      input
      |> Map.delete("agent")
      |> Definition.name_triggers()

    with :ok <- Wardrik.Declarations.check_changeable(scope, id),
         :ok <- check_room(wardrik, id),
         :ok <- put_boundary(wardrik, id, scope.policy),
         :ok <- write_after(wardrik, id, definition["policy"]) do
      apply_definition(scope, id, definition)
    end
  end

  @doc """
  Changes the fields of the agent's definition that `input` gives, and keeps the other fields.
  The agent's policy boundary doesn't change. Brings the agent to its new definition.
  """
  @spec revise(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def revise(%Scope{wardrik: wardrik} = scope, %{"agent" => id} = input) do
    with :ok <- Wardrik.Declarations.check_changeable(scope, id),
         {:ok, definition} <- Running.definition(wardrik, id) do
      apply_definition(scope, id, Map.merge(definition, Map.delete(input, "agent")))
    end
  end

  defp check_room(%Wardrik{agents: agents} = wardrik, id) do
    agents
    |> Keyword.fetch!(:max)
    |> fit_agent(wardrik, id)
  end

  defp fit_agent(:infinity, _wardrik, _id), do: :ok

  defp fit_agent(max, wardrik, id) do
    case Definitions.fetch(wardrik, id) do
      {:ok, _definition} -> :ok
      :error -> count_room(wardrik, max)
    end
  end

  defp count_room(wardrik, max) do
    count =
      wardrik
      |> Definitions.ids()
      |> Enum.count_until(max)

    if count < max,
      do: :ok,
      else:
        {:error,
         Error.new(
           :forbidden,
           "You can't define more than #{max} agents, because agents.max is #{max}. " <>
             "Forget an agent you don't need, or raise agents.max."
         )}
  end

  defp apply_definition(%Scope{wardrik: wardrik} = scope, id, definition) do
    with {:ok, opts} <- Wardrik.Resolution.resolve(wardrik, id, definition),
         reset = Running.reset_unreadable(wardrik, id),
         {:ok, reset} <- bring(wardrik, id, opts, reset),
         :ok <- save(wardrik, id, definition),
         {:ok, snapshot} <- Agent.read(scope, %{"agent" => id}) do
      Changes.record(scope, type: "agent.defined", agent: id)
      {:ok, if(reset == [], do: snapshot, else: Map.put(snapshot, "reset", reset))}
    end
  end

  # A saved state only the agent can tell it can't read is found as it starts; start it over too.
  defp bring(wardrik, id, opts, reset) do
    case Running.bring(wardrik, opts) do
      {:ok, _pid} ->
        {:ok, reset}

      {:error, %Error{type: :conflict}} = error ->
        start_over(wardrik, id, opts, reset, error)

      error ->
        error
    end
  end

  defp start_over(wardrik, id, opts, reset, error) do
    case Running.reset_unreadable(wardrik, id) do
      [] -> error
      again -> with {:ok, _pid} <- Running.bring(wardrik, opts), do: {:ok, reset ++ again}
    end
  end

  defp save(wardrik, id, definition) do
    triggers = Map.get(definition, "triggers", [])

    zone = Wardrik.Resolution.timezone(wardrik, definition)

    with :ok <- Definitions.put(wardrik, id, definition),
         :ok <-
           wardrik
           |> Wardrik.triggers()
           |> Wardrik.Triggers.put(id, triggers, timezone: zone) do
      :ok
    else
      {:error, reason} ->
        {:error,
         Error.new(
           :unavailable,
           "#{id} wasn't saved: #{Reason.message(reason)}. Define it again."
         )}
    end
  end

  @doc """
  Returns the agent's definition, tools it names that aren't there yet, when each of its triggers
  runs next and last ran, and which are paused. `"source"` is `"config"` when the agent's
  `Wardrik.Declarations` declare it, and `"runtime"` when it was defined through the API.
  """
  @spec definition(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def definition(%Scope{wardrik: wardrik}, %{"agent" => id}) do
    with {:ok, definition} <- Running.definition(wardrik, id) do
      {:ok,
       %{
         "definition" => definition,
         "source" => name_source(wardrik, id),
         "missing" => Wardrik.Resolution.missing(wardrik, id, definition),
         "next_runs" => Snapshot.next_runs(wardrik, id),
         "last_runs" => Snapshot.last_runs(wardrik, id),
         "paused" => Snapshot.pauses(wardrik, id)
       }}
    end
  end

  defp name_source(wardrik, id),
    do: if(Wardrik.Declarations.declared?(wardrik, id), do: "config", else: "runtime")

  @doc "Stops the agent, and deletes its history, its conversations, its event logs and its definition."
  @spec forget(Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def forget(%Scope{wardrik: wardrik} = scope, %{"agent" => id}) do
    with :ok <- Snapshot.check_known(wardrik, {id, nil}),
         :ok <- Wardrik.Declarations.check_changeable(scope, id),
         :ok <- forget_agent(wardrik, id) do
      Changes.record(scope, type: "agent.forgotten", agent: id)
      {:ok, nil}
    end
  end

  @doc "Starts the agent from its definition, unless it's running."
  @spec spawn(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def spawn(%Scope{wardrik: wardrik} = scope, %{"agent" => id}) do
    asleep? = Running.whereis(wardrik, id) == nil

    with {:ok, _pid} <- Running.ensure_awake(wardrik, id) do
      if asleep?, do: Changes.record(scope, type: "agent.spawned", agent: id)
      {:ok, %{"agent" => Snapshot.summary(wardrik, {id, nil})}}
    end
  end

  @doc "Stops the agent but keeps its history. It sleeps until something asks it."
  @spec stop(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def stop(%Scope{wardrik: wardrik} = scope, input) do
    key = Running.key(input)

    with :ok <- Snapshot.check_known(wardrik, key) do
      handle_stop(scope, key, Running.whereis(wardrik, key))
      {:ok, %{"agent" => asleep_now(Snapshot.summary(wardrik, key))}}
    end
  end

  defp asleep_now(%{"status" => "unreadable"} = summary), do: summary
  defp asleep_now(summary), do: %{summary | "status" => "asleep"}

  @doc "Clears the agent's history and its digest, and restarts it from its definition."
  @spec clear(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def clear(%Scope{wardrik: wardrik} = scope, input) do
    {agent, conversation} = key = Running.key(input)

    with :ok <- Snapshot.check_known(wardrik, key),
         :ok <- idle(wardrik, key),
         {:ok, definition} <- Running.definition(wardrik, agent),
         {:ok, opts} <- Wardrik.Resolution.resolve(wardrik, agent, definition),
         before = messages(wardrik, key),
         agents = Wardrik.agents(wardrik),
         :ok <- WardrikCore.delete(agents, key),
         :ok <- delete_digest(wardrik, key),
         {:ok, _pid} <- Running.bring(wardrik, Running.put_conversation(opts, conversation)) do
      subject = Wardrik.EventLog.CloudEvent.subject(agent)
      cleared = {"conversation.cleared", subject, %{"messages_before" => before}}
      events = Wardrik.events(wardrik)
      :ok = Wardrik.EventLog.append(events, key, cleared)
      Changes.record(scope, type: "agent.cleared", agent: key)
      Agent.read(scope, input)
    end
  end

  defp delete_digest(wardrik, key) do
    with {:error, reason} <- Wardrik.Digest.delete(wardrik, key),
         do:
           {:error,
            Error.new(
              :unavailable,
              "The digest of #{Running.describe(key)} wasn't deleted: #{Reason.message(reason)}"
            )}
  end

  @doc """
  Lists the tool calls the agent is running, with how long each has run. A sleeping agent runs no
  tool calls, so the list is empty and the agent stays asleep.
  """
  @spec calls(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def calls(%Scope{wardrik: wardrik}, input) do
    key = Running.key(input)

    with :ok <- Snapshot.check_known(wardrik, key) do
      calls =
        wardrik
        |> Running.whereis(key)
        |> list_calls(wardrik, key)

      {:ok, %{"calls" => calls}}
    end
  end

  @doc "Kills one running tool call. The model gets an error."
  @spec kill(Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def kill(%Scope{wardrik: wardrik} = scope, %{"call" => call} = input) do
    key = Running.key(input)

    with {:ok, pid} <- Snapshot.running(wardrik, key) do
      case WardrikCore.kill(pid, call) do
        :ok ->
          Changes.record(scope,
            type: "call.killed",
            agent: key,
            data: %{"call" => %{"id" => call}}
          )

          {:ok, nil}

        {:error, :not_running} ->
          {:error, Error.new(:not_found, "#{Running.describe(key)} isn't running #{call}.")}
      end
    end
  end

  @doc """
  Stops the agent and deletes all its data: its saved state, its conversations, its event logs, its
  files and digests, its definition, its triggers, what it spent, and the questions other agents asked it.
  """
  @spec forget_agent(Wardrik.t(), String.t()) :: :ok | {:error, Error.t()}
  def forget_agent(wardrik, id) do
    tree = Wardrik.Workspace.Agents.tree(id)
    events = Wardrik.events(wardrik)
    triggers = Wardrik.triggers(wardrik)

    with :ok <- delete(wardrik, id),
         :ok <- Wardrik.Operations.Conversations.delete_agent(wardrik, id),
         :ok <- Wardrik.EventLog.delete(events, [id]),
         :ok <- Wardrik.Workspace.Files.delete_tree(wardrik.store, tree),
         :ok <- Wardrik.Digest.delete_agent(wardrik, id),
         :ok <- Definitions.delete(wardrik, id),
         :ok <- Wardrik.Triggers.put(triggers, id, []),
         :ok <- Wardrik.Spending.delete(wardrik, id),
         :ok <- Wardrik.Delegation.delete_agent(wardrik, id) do
      :ok
    else
      {:error, reason} ->
        {:error, Error.new(:unavailable, "#{id} wasn't forgotten: #{Reason.message(reason)}")}
    end
  end

  @doc """
  Stops one of an agent's conversations and deletes all its data: its saved state, its digest, its
  record and its event log. The agent, its other files and its other conversations stay.

  The record goes after the digest, so that a caller that finds conversations by their records
  finds this one again when the digest wasn't deleted.
  """
  @spec forget_conversation(Wardrik.t(), Wardrik.EventLog.log()) :: :ok | {:error, Error.t()}
  def forget_conversation(wardrik, {agent, _id} = key) do
    agents = Wardrik.agents(wardrik)
    events = Wardrik.events(wardrik)

    with :ok <- WardrikCore.delete(agents, key),
         :ok <- Wardrik.Digest.delete(wardrik, key),
         :ok <- Wardrik.Operations.Conversations.delete(wardrik, key),
         :ok <- Wardrik.EventLog.delete(events, [key]) do
      :ok
    else
      {:error, reason} ->
        {:error,
         Error.new(
           :unavailable,
           "A conversation of #{agent} wasn't forgotten: #{Reason.message(reason)}"
         )}
    end
  end

  defp delete(wardrik, id) do
    agents = Wardrik.agents(wardrik)

    deleted =
      for key <- Enum.uniq([{id, nil} | Running.list_saved_keys(wardrik, id)]),
          do: WardrikCore.delete(agents, key)

    Enum.find(deleted, :ok, &(&1 != :ok))
  end

  defp write_after(wardrik, id, %{"allow_after" => _rules}) do
    if Wardrik.Declarations.declared?(wardrik, id),
      do: :ok,
      else:
        {:error,
         Error.new(
           :invalid_request,
           "A definition writes allow_after only in an agent file; name a policy that has it."
         )}
  end

  defp write_after(_wardrik, _id, _policy), do: :ok

  defp put_boundary(_wardrik, _id, nil), do: :ok
  defp put_boundary(wardrik, id, name), do: Definitions.put_boundary(wardrik, id, name)

  defp handle_stop(_scope, _key, nil), do: :ok

  defp handle_stop(scope, key, pid) do
    :ok = WardrikCore.stop(pid)
    Changes.record(scope, type: "agent.stopped", agent: key)
  end

  defp idle(wardrik, key) do
    events = Wardrik.events(wardrik)
    activity = Wardrik.EventLog.activity(events, key)

    case Snapshot.status(activity) do
      "idle" ->
        :ok

      status ->
        {:error,
         Error.new(:conflict, "#{Running.describe(key)} is #{status}; clear it once it's idle.")}
    end
  end

  defp messages(wardrik, key) do
    case Running.whereis(wardrik, key) do
      nil -> 0
      pid -> length(WardrikCore.history(pid))
    end
  end

  defp list_calls(nil, _wardrik, _key), do: []

  defp list_calls(_pid, wardrik, key) do
    now = DateTime.utc_now()
    events = Wardrik.events(wardrik)
    activity = Wardrik.EventLog.activity(events, key)

    for %{"type" => "wardrik.tool_call.started", "tool" => tool, "since" => since} = call <-
          activity["doing"],
        run = call["run"],
        do: %{
          "id" => tool["call"]["id"],
          "name" => tool["name"],
          "run" => run,
          "elapsed_ms" => measure_elapsed(since, now)
        }
  end

  defp measure_elapsed(since, now) do
    {:ok, started, _offset} = DateTime.from_iso8601(since)
    max(DateTime.diff(now, started, :millisecond), 0)
  end
end
