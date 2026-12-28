defmodule Wardrik.Operations.Snapshot do
  @moduledoc false

  alias Wardrik.Error
  alias Wardrik.EventLog.Encoder.Value
  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot.Batch
  alias Wardrik.Scope

  @pressing ~w(unreadable parked running idle asleep)

  @doc ~S|Returns `"idle"`, `"running"`, or `"parked"` when waiting on a person.|
  @spec status(map()) :: String.t()
  def status(%{"doing" => []}), do: "idle"

  def status(%{"doing" => doing}) do
    if Enum.any?(doing, &(&1["type"] == "wardrik.run.interrupted")),
      do: "parked",
      else: "running"
  end

  @doc "Returns the calls the agent waits on a person for."
  @spec interrupts(map()) :: [map()]
  def interrupts(activity) do
    activity
    |> list_parked()
    |> Enum.flat_map(& &1["interrupts"])
  end

  @doc "Returns the runs that wait on a person, each with its `\"interrupts\"`."
  @spec list_parked(map()) :: [map()]
  def list_parked(%{"doing" => doing}),
    do: Enum.filter(doing, &(&1["type"] == "wardrik.run.interrupted"))

  @doc """
  Returns the `"status"` of each agent and conversation in `activities`, by its key: its activity's
  while it runs, else `"asleep"`, or `"unreadable"` with the `"problem"` while its saved state can't
  be read. `activities` has what each one is doing, by its key.
  """
  @spec list_standings(Wardrik.t(), %{Running.key() => map()}) :: %{Running.key() => map()}
  def list_standings(wardrik, activities) do
    {asleep, awake} = Enum.split_with(activities, &asleep?(wardrik, &1))
    unreadable = Running.list_unreadable(wardrik, Enum.map(asleep, &elem(&1, 0)))
    running = Map.new(awake, fn {key, activity} -> {key, %{"status" => status(activity)}} end)

    asleep
    |> Map.new(fn {key, _activity} -> {key, describe_asleep(unreadable[key])} end)
    |> Map.merge(running)
  end

  defp asleep?(wardrik, {key, _activity}), do: Running.whereis(wardrik, key) == nil

  defp describe_asleep(nil), do: %{"status" => "asleep"}
  defp describe_asleep(reason), do: %{"status" => "unreadable", "problem" => reason}

  @doc """
  Returns the agent `key`'s `"status"`. A sleeping agent that crashed for good is `"crashed"`, with
  the `"problem"` and `"crashed_at"`. That reads the agent's whole saved state, so
  `list_standings/2` and other lists leave it out.
  """
  @spec read_standing(Wardrik.t(), Running.key(), map()) :: map()
  def read_standing(wardrik, key, activity) do
    standings = list_standings(wardrik, %{key => activity})
    check_crashed(wardrik, key, Map.fetch!(standings, key))
  end

  defp check_crashed(wardrik, key, %{"status" => "asleep"} = standing) do
    case Running.fetch_crash(wardrik, key) do
      {:ok, crashed} -> describe_crash(crashed)
      :error -> standing
    end
  end

  defp check_crashed(_wardrik, _key, standing), do: standing

  defp describe_crash(%{reason: reason, at: at}) do
    problem =
      "It crashed too often, so it isn't restarted on its own. Its last crash: #{reason}. " <>
        "Asking it something starts it again."

    standing = %{"status" => "crashed", "problem" => problem}
    put_crashed_at(standing, at)
  end

  defp put_crashed_at(standing, nil), do: standing

  defp put_crashed_at(standing, at) do
    crashed_at = DateTime.to_iso8601(at)
    Map.put(standing, "crashed_at", crashed_at)
  end

  @doc "Returns the agent `key`'s summary in the shape that lists show."
  @spec summary(Wardrik.t(), Running.key()) :: map()
  def summary(wardrik, key) do
    batch = Batch.read(wardrik, [key])
    summarize(wardrik, key, batch)
  end

  @doc """
  Returns one summary for each agent in `agents` in the shape that `agents.list` lists. Each entry
  of `agents` is the agent's ID and the keys of its conversations. What the summaries need is read
  once for all the agents.

    * `"status"` - the most pressing status of the agent's conversations: `"unreadable"`, then
      `"parked"`, `"running"`, `"idle"` and `"asleep"`.
    * `"pending"` - the number of messages queued in all of the agent's conversations.
    * `"node"` - the node that runs one of the agent's conversations, checking the main
      conversation first.
    * `"display_name"` - see `Wardrik.Resolution.read_display_names/2`.
    * `"conversations"` and `"last_message_at"` - see
      `Wardrik.Operations.Conversations.summarize_agent/1`.
  """
  @spec summarize_agents(Wardrik.t(), [{String.t(), [Running.key()]}]) :: [map()]
  def summarize_agents(wardrik, agents) do
    batch = Batch.read(wardrik, Enum.flat_map(agents, &elem(&1, 1)))

    records =
      wardrik
      |> Conversations.list_saved()
      |> Enum.group_by(& &1.agent)

    for {agent, keys} <- agents do
      conversations =
        records
        |> Map.get(agent, [])
        |> Conversations.summarize_agent()

      keys
      |> Enum.map(&summarize(wardrik, &1, batch))
      |> combine()
      |> Map.merge(conversations)
    end
  end

  defp combine([main | _others] = summaries) do
    pressing = Enum.min_by(summaries, &rank/1)

    main
    |> Map.merge(Map.take(pressing, ["status", "problem"]))
    |> Map.put("pending", Enum.sum_by(summaries, & &1["pending"]))
    |> Map.put("node", Enum.find_value(summaries, & &1["node"]))
    |> Map.delete("conversation")
  end

  defp rank(%{"status" => status}), do: Enum.find_index(@pressing, &(&1 == status))

  defp summarize(wardrik, {agent, conversation} = key, batch) do
    activity = Map.fetch!(batch.activities, key)
    definition = Map.get(batch.definitions, agent, %{})

    %{
      "id" => agent,
      "node" => find_node(wardrik, key),
      "pending" => activity["pending"],
      "next_run" => iso8601(batch.next_runs[agent]),
      "spent_today" => Map.fetch!(batch.spent, agent)
    }
    |> Map.merge(describe_definition(wardrik, definition))
    |> Map.merge(Map.fetch!(batch.standings, key))
    |> Value.put("display_name", batch.names[agent])
    |> conversation(conversation)
  end

  @doc """
  Returns the agent's `"description"`, `"model"` and `"channels"`, from its definition, where it has
  them, and its `"display_name"`. The model falls back to the deployment's.
  """
  @spec describe(Wardrik.t(), String.t()) :: map()
  def describe(wardrik, agent) do
    definitions = Wardrik.Definitions.fetch_many(wardrik, [agent])
    names = Wardrik.Resolution.read_display_names(wardrik, definitions)

    wardrik
    |> describe_definition(Map.get(definitions, agent, %{}))
    |> Value.put("display_name", names[agent])
  end

  defp describe_definition(wardrik, definition) do
    wardrik.defaults
    |> Map.merge(definition)
    |> Map.take(["description", "model"])
    |> Map.merge(Map.take(definition, ["channels"]))
    |> Map.reject(fn {_key, value} -> value in [nil, []] end)
  end

  @doc "Puts `conversation` in `output`, where it's one."
  @spec conversation(map(), String.t() | nil) :: map()
  def conversation(output, nil), do: output
  def conversation(output, conversation), do: Map.put(output, "conversation", conversation)

  @doc "Returns each trigger's next run by name. Webhooks are `nil`."
  @spec next_runs(Wardrik.t(), String.t()) :: %{String.t() => String.t() | nil}
  def next_runs(wardrik, id) do
    wardrik
    |> trigger_runs(id)
    |> Map.new(&{&1.name, iso8601(&1.next_at)})
  end

  @doc """
  Returns when each of the agent `id`'s triggers last ran and how the run went, by name. A
  trigger that hasn't run yet is left out.
  """
  @spec last_runs(Wardrik.t(), String.t()) :: %{String.t() => map()}
  def last_runs(wardrik, id) do
    wardrik
    |> trigger_runs(id)
    |> Enum.filter(& &1.last_at)
    |> Map.new(&{&1.name, describe_last_run(&1)})
  end

  @doc "Returns the agent `id`'s paused triggers, by name, each with when and why it was paused."
  @spec pauses(Wardrik.t(), String.t()) :: %{String.t() => map()}
  def pauses(wardrik, id) do
    wardrik
    |> trigger_runs(id)
    |> Enum.filter(& &1.paused_at)
    |> Map.new(&{&1.name, describe_paused(&1)})
  end

  defp describe_paused(runs),
    do: %{"at" => iso8601(runs.paused_at), "reason" => Atom.to_string(runs.paused_reason)}

  defp trigger_runs(wardrik, id) do
    wardrik
    |> Wardrik.triggers()
    |> Wardrik.Triggers.runs(id)
  end

  defp describe_last_run(runs),
    do: %{"at" => iso8601(runs.last_at), "status" => Atom.to_string(runs.last_status)}

  @doc "Returns when the agent `id`'s next scheduled trigger runs, or `nil`."
  @spec next_run(Wardrik.t(), String.t()) :: String.t() | nil
  def next_run(wardrik, id) do
    wardrik
    |> Wardrik.triggers()
    |> Wardrik.Triggers.list(id)
    |> Enum.map(fn {_trigger, next_at} -> next_at end)
    |> Enum.reject(&is_nil/1)
    |> Enum.min(DateTime, fn -> nil end)
    |> iso8601()
  end

  defp iso8601(nil), do: nil
  defp iso8601(at), do: DateTime.to_iso8601(at)

  @doc "Returns the node the agent `key` runs on, or `nil` if it's asleep."
  @spec find_node(Wardrik.t(), Running.key()) :: String.t() | nil
  def find_node(wardrik, key) do
    case Running.whereis(wardrik, key) do
      nil -> nil
      pid -> to_string(node(pid))
    end
  end

  @doc "Returns `:ok` if the agent `key` exists, or a `not_found` error."
  @spec check_known(Wardrik.t(), Running.key()) :: :ok | {:error, Error.t()}
  def check_known(wardrik, key) do
    if Running.known?(wardrik, key),
      do: :ok,
      else: {:error, Error.new(:not_found, "There's no agent #{Running.describe(key)}.")}
  end

  @doc "Returns the running agent `key`, or a `not_found` error if it's asleep."
  @spec running(Wardrik.t(), Running.key()) :: {:ok, pid()} | {:error, Error.t()}
  def running(wardrik, key) do
    with :ok <- check_known(wardrik, key) do
      case Running.whereis(wardrik, key) do
        nil -> {:error, Error.new(:not_found, "#{Running.describe(key)} sleeps.")}
        pid -> {:ok, pid}
      end
    end
  end

  @doc "Returns whether `event` is one of `types`. Always `true` if `types` is `nil`."
  @spec typed?(map(), [String.t()] | nil) :: boolean()
  def typed?(_event, nil), do: true
  def typed?(%{"type" => "wardrik.events.dropped"}, _types), do: true
  def typed?(%{"type" => type}, types), do: type in types

  @doc "Returns a page of the given logs."
  @spec page(Scope.t(), Wardrik.EventLog.resources(), keyword()) ::
          {:ok, map()} | {:error, Error.t()}
  def page(%Scope{wardrik: wardrik}, resources, opts) do
    wardrik
    |> Wardrik.events()
    |> Wardrik.EventLog.page(resources, Enum.reject(opts, &match?({_key, nil}, &1)))
    |> cursor_read()
  end

  @doc """
  Returns the paging options in `input`: `"order"`, with `"after"` oldest first or `"before"`
  newest first, and `"limit"`.
  """
  @spec paging(map()) :: {:ok, keyword()} | {:error, Error.t()}
  def paging(%{"order" => "newest", "after" => _after}),
    do:
      {:error, Error.new(:invalid_request, "Newest first reads before a cursor, not after one.")}

  def paging(%{"order" => "newest"} = input),
    do: {:ok, [order: :newest, before: input["before"], limit: input["limit"]]}

  def paging(%{"before" => _before}),
    do: {:error, Error.new(:invalid_request, "before reads newest first; set order to newest.")}

  def paging(input), do: {:ok, [after: input["after"], limit: input["limit"]]}

  @doc "Streams the given logs."
  @spec stream(Scope.t(), Wardrik.EventLog.resources(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def stream(%Scope{wardrik: wardrik}, resources, opts) do
    wardrik
    |> Wardrik.events()
    |> Wardrik.EventLog.stream(resources, Enum.reject(opts, &match?({_key, nil}, &1)))
    |> cursor_read()
  end

  defp cursor_read({:ok, read}), do: {:ok, read}

  defp cursor_read({:error, :invalid_cursor}),
    do: {:error, Error.new(:invalid_request, "The cursor doesn't read.")}
end
