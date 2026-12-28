defmodule WardrikDaemon.Agents do
  @moduledoc """
  Defines the agents in `agents/`. It's the daemon's `Wardrik.Declarations`.

  On reload:

    * if only settings under `models` changed, the daemon applies them.
    * if another setting in `config.yaml` or a saved one, or `policies/`, changed, the daemon restarts.
    * if `config.yaml` or a policy doesn't read, the daemon keeps what it read at start, and the
      reload's problems say why.
    * a changed file's agent gets its new definition and keeps its ID.
    * a removed file's agent is forgotten.
    * agents made from a file's agent, such as members' own agents, are defined again from it.
    * a file that doesn't read keeps its last definition, and the log says why.
    * a file can't take a name another agent of its org has, nor change its agent's owner.
    * nodes reloading at once give a new file one agent: the first to claim its name.

  The API can't change or forget an agent that a file declares. Reload defines the agent in a
  scope whose actor is its file, for example `{:declaration, "agents/triage.md"}`. The audit
  lists that actor in `assumed_by`.

  ## Options

    * `:wardrik` - the Wardrik.
    * `:dir` - the `agents/` directory.
    * `:config` - the `WardrikDaemon.Config`.
    * `:restart` - restarts the daemon if its configuration changed other than under `models`, whose
      settings it applies. Returns `{:ok, :restarting}` if
      it does, `{:ok, :unchanged}`, or `{:error, why}` if the configuration doesn't read.
    * `:store` - where it keeps agents' records.
  """

  @behaviour Wardrik.Declarations

  alias WardrikDaemon.AgentFile
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config.Access

  require Logger

  @key "agent files"

  @impl Wardrik.Declarations
  def declared?(opts, id) do
    declared = declare(opts)
    id in Map.values(declared)
  end

  @impl Wardrik.Declarations
  def reload(opts) do
    restart = opts[:restart] || fn -> {:ok, :unchanged} end

    case restart.() do
      {:ok, :restarting} -> []
      {:ok, :unchanged} -> define_all(opts)
      {:error, why} -> [log(why) | define_all(opts)]
    end
  end

  defp define_all(opts) do
    last = declare(opts)
    read = for path <- files(opts), do: {path, claim(opts, path, last)}

    declared =
      for {path, result} <- read,
          file = Path.basename(path),
          id = declares(result, last[file]),
          into: %{},
          do: {file, id}

    claimed = Map.values(last)
    gone = Enum.uniq(claimed) -- Map.values(declared)

    {:ok, _vsn} = Wardrik.Store.put(opts[:store], @key, declared)

    problems =
      Enum.map(read, &define(opts, &1)) ++
        Enum.map(gone, &forget(opts, &1)) ++
        Enum.flat_map(read, &follow(opts, &1))

    for problem <- problems, problem != :ok, do: log(problem)
  end

  defp log(problem) do
    Logger.warning("The deployment #{problem}")
    problem
  end

  @doc "Returns the scope agents are defined in: the deployment's admin's. See `WardrikDaemon.Config.Access`."
  @spec scope(keyword()) :: Wardrik.Scope.t()
  def scope(opts), do: Wardrik.as(opts[:wardrik], Access.admin())

  defp act_as_file(opts, path) do
    name = Path.basename(path)

    file =
      opts[:dir]
      |> Path.basename()
      |> Path.join(name)

    scope = scope(opts)
    %{scope | actor: {:declaration, file}}
  end

  defp files(opts) do
    opts[:dir]
    |> Path.join("*.md")
    |> Path.wildcard()
    |> Enum.sort()
  end

  defp declare(opts), do: Wardrik.Store.get(opts[:store], @key) || %{}

  # The file's agent keeps the ID a file gave it. A new one gets a new ID, unless another agent
  # has its name.
  defp claim(opts, path, last) do
    with {:ok, agent, definition} <- AgentFile.read(path, opts[:config]) do
      case AgentRecords.fetch_by_name(opts[:store], agent.org, agent.name) do
        {:ok, record} -> keep(opts, {agent, definition}, record, record.id in Map.values(last))
        :error -> create(opts, {agent, definition})
      end
    end
  end

  defp keep(_opts, {%{owner: owner}, definition}, %{owner: owner} = record, true),
    do: {:ok, record, definition}

  defp keep(_opts, {agent, _definition}, record, true),
    do:
      {:error,
       "#{agent.name} is #{record.owner}'s agent. Remove its file and reload before giving it to #{agent.owner}."}

  defp keep(opts, declared, _record, false), do: create(opts, declared)

  # A name an agent made through the API has stays its own while the agent is defined. A name
  # another node's reload claimed for this file is this file's agent, defined or not yet.
  defp create(opts, {agent, definition}) do
    case AgentRecords.create(opts[:store],
           owner: agent.owner,
           name: agent.name,
           source: :file,
           replaces: &(not same_file?(&1, agent) and gone?(opts, &1))
         ) do
      {:ok, record} ->
        {:ok, record, definition}

      {:error, {:taken, record}} ->
        if same_file?(record, agent),
          do: {:ok, record, definition},
          else: {:error, "#{agent.name} is the name of another agent in #{agent.org}."}
    end
  end

  defp same_file?(record, agent), do: AgentRecords.file?(record) and record.owner == agent.owner

  @doc """
  Returns the names that people see for the agents of `records`, by ID, in the Wardrik named
  `wardrik`: each one's definition's `display_name`, or else its record's name.
  """
  @spec read_display_names(atom(), [AgentRecords.t()]) :: %{String.t() => String.t()}
  def read_display_names(wardrik, records) do
    definitions =
      wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.Definitions.fetch_many(Enum.map(records, & &1.id))

    Map.new(records, fn %{id: id, name: name} ->
      definition = Map.get(definitions, id, %{})
      {id, Map.get(definition, "display_name", name)}
    end)
  end

  @doc "Returns whether the agent of `record` is gone: forgotten, or never defined."
  @spec gone?(keyword(), AgentRecords.t()) :: boolean()
  def gone?(opts, record) do
    definition =
      opts
      |> scope()
      |> Wardrik.run("agent.definition", %{"agent" => record.id})

    match?({:error, %Wardrik.Error{type: :not_found}}, definition)
  end

  defp declares({:ok, record, _definition}, _last), do: record.id
  defp declares({:error, _why}, last), do: last

  defp define(_opts, {path, {:error, why}}), do: "didn't read an agent. #{path}: #{why}"

  defp define(opts, {path, {:ok, record, definition}}) do
    with {:ok, definition} <-
           AgentRecords.replace_shared_names(opts[:store], record.org, definition),
         {:ok, snapshot} <-
           opts
           |> act_as_file(path)
           |> Wardrik.run("agent.define", Map.put(definition, "agent", record.id)) do
      start_over(snapshot, record, path)
    else
      {:error, %Wardrik.Error{message: message}} ->
        "didn't define #{record.name}. #{path}: #{message}"

      {:error, why} ->
        "didn't define #{record.name}. #{path}: #{why}"
    end
  end

  # Members' own agents follow the agent they were made from.
  defp follow(opts, {_path, {:ok, record, _definition}}),
    do: WardrikDaemon.Direct.Members.follow(opts, record.id)

  defp follow(_opts, {_path, {:error, _why}}), do: []

  defp start_over(%{"reset" => reset}, record, path),
    do: "started #{record.name} over. #{path}: #{Enum.join(reset, " ")}"

  defp start_over(_snapshot, _record, _path), do: :ok

  defp forget(opts, id) do
    scope = scope(opts)

    case Wardrik.run(scope, "agent.forget", %{"agent" => id}) do
      {:error, %Wardrik.Error{type: type} = error} when type != :not_found ->
        "didn't forget #{read_name(opts, id)}, whose file is gone: #{error.message}"

      _forgotten ->
        with {:ok, record} <- AgentRecords.fetch(opts[:store], id),
             do: AgentRecords.delete(opts[:store], record)

        :ok
    end
  end

  defp read_name(opts, id) do
    case AgentRecords.fetch(opts[:store], id) do
      {:ok, record} -> record.name
      :error -> id
    end
  end
end
