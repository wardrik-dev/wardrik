defmodule WardrikDaemon.SavedTools do
  @moduledoc """
  What the tools that owners save have in common, such as computers and APIs: an agent gets one by
  listing its name in `tools`.

      saved = WardrikDaemon.SavedTools.new(WardrikDaemon.OwnedAPIs, operations)
      :ok = WardrikDaemon.SavedTools.check_free(saved, "github")

  A module of saved tools is a `Wardrik.Owned` that says which action lets one owner use another's,
  and lists, saves and removes them. `WardrikDaemon.Operations` runs its `<kind>.list`, `<kind>.put`
  and `<kind>.remove` operations.
  """

  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Resolution
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Operations
  alias WardrikDaemon.SavedTool

  @reserved "files"

  @doc "Returns the action and resource that let an owner's agents use another owner's tool."
  @callback use() :: {String.t(), atom()}

  @doc "Lists the owner's tools of this kind in the shape that the operation `<kind>.list` answers."
  @callback list(Operations.t(), owner :: String.t()) :: {:ok, map()}

  @doc "Saves the owner's tool `\"name\"` in `input`, or replaces it."
  @callback put(Operations.t(), input :: map()) :: {:ok, map()} | {:error, Error.t()}

  @doc "Removes the owner's tool `\"name\"` in `input`. Returns it as it was."
  @callback remove(Operations.t(), input :: map()) :: {:ok, map()} | {:error, Error.t()}

  @doc "Returns what one tool of this kind is called in a sentence, such as `\"computer\"`."
  @callback noun() :: String.t()

  @doc "Lists the names of the deployment's tools of this kind that `config.yaml` declares."
  @callback list_declared_names(Operations.t()) :: [String.t()]

  @enforce_keys [:module, :operations]
  defstruct [:module, :operations]

  @typedoc "A module of saved tools, and the operations of the caller that works on them."
  @type t() :: %__MODULE__{module: module(), operations: Operations.t()}

  @doc "Returns `module`'s saved tools, for the caller of `operations`."
  @spec new(module(), Operations.t()) :: t()
  def new(module, %Operations{} = operations),
    do: %__MODULE__{module: module, operations: operations}

  @doc "Returns `tool` in the store's shape. A module of saved tools uses it as `dump/1`."
  @spec dump(SavedTool.t()) :: map()
  def dump(%SavedTool{} = tool) do
    tool
    |> Map.from_struct()
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
  end

  @doc "Reads a record that `dump/1` gave. A module of saved tools uses it as `load/2`."
  @spec load(pos_integer(), map()) :: {:ok, SavedTool.t()}
  def load(1, %{"owner" => owner, "name" => name, "fields" => fields, "references" => references}),
      do: {:ok, %SavedTool{owner: owner, name: name, fields: fields, references: references}}

  @doc """
  Returns the owner's tool `"name"` in `input`. A tool that `config.yaml` declares is a mistake, and
  any other missing tool is not found.
  """
  @spec fetch(t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def fetch(%__MODULE__{module: module} = saved, %{"owner" => owner, "name" => name} = input) do
    wardrik = fetch_wardrik(saved)

    case Owned.get(wardrik, module, Owned.reference(owner, name)) do
      nil -> {:error, describe_missing(saved, input)}
      record -> {:ok, record}
    end
  end

  defp describe_missing(%__MODULE__{module: module} = saved, %{"owner" => owner, "name" => name}) do
    declared = module.list_declared_names(saved.operations)

    if owner == Owned.deployment() and name in declared,
      do:
        Error.new(
          :invalid_request,
          "#{name} comes from config.yaml. To remove it, delete it from the file and reload."
        ),
      else: Error.new(:not_found, "#{owner} has no #{module.noun()} #{name}.")
  end

  @doc "Shows a saved tool as `<kind>.list` answers it, with the agents that use it."
  @spec show(t(), map()) :: map()
  def show(%__MODULE__{} = saved, %{owner: owner, name: name, fields: fields} = record) do
    users = list_users(saved, record)

    Map.merge(fields, %{
      "owner" => owner,
      "name" => name,
      "source" => "runtime",
      "agents" => show_agents(saved, users)
    })
  end

  @doc "Returns the running Wardrik."
  @spec fetch_wardrik(t()) :: Wardrik.t()
  def fetch_wardrik(%__MODULE__{operations: %Operations{daemon: daemon}}),
    do: Wardrik.Instance.fetch!(daemon.wardrik)

  @doc "Returns `:ok` unless `name` is taken by a tool in the deployment's configuration."
  @spec check_free(t(), String.t()) :: :ok | {:error, Error.t()}
  def check_free(%__MODULE__{} = saved, name) do
    wardrik = fetch_wardrik(saved)

    if name == @reserved or Map.has_key?(wardrik.capabilities, name),
      do:
        {:error,
         Error.new(
           :conflict,
           "#{name} is the name of a tool in the deployment's configuration. Use another name, " <>
             "such as #{name}-2."
         )},
      else: :ok
  end

  @doc "Returns `:ok` unless an agent uses `record`."
  @spec check_unused(t(), map()) :: :ok | {:error, Error.t()}
  def check_unused(%__MODULE__{} = saved, %{name: name} = record) do
    case list_users(saved, record) do
      [] ->
        :ok

      users ->
        agents = Enum.map_join(users, ", ", & &1.name)

        {:error,
         Error.new(
           :conflict,
           "These agents use #{name}: #{agents}. Remove #{name} from their tools first."
         )}
    end
  end

  @doc "Returns the agents that use `record`: they list its name, and their owner gets this one."
  @spec list_users(t(), map()) :: [AgentRecords.t()]
  def list_users(%__MODULE__{module: module} = saved, %{owner: owner, name: name}) do
    wardrik = fetch_wardrik(saved)
    use = module.use()
    named = for %{name: ^name} = record <- Owned.all(wardrik, module), do: record

    for agent <- list_agents(saved, name),
        match?(%{owner: ^owner}, Owned.choose(wardrik, %Principal{id: agent.owner}, named, use)),
        do: agent
  end

  @doc "Returns the agents that list `name` in their tools."
  @spec list_agents(t(), String.t()) :: [AgentRecords.t()]
  def list_agents(%__MODULE__{operations: %Operations{daemon: daemon}} = saved, name) do
    wardrik = fetch_wardrik(saved)

    ids = list_listing(wardrik, [name])
    records = AgentRecords.fetch_many(daemon.store, ids)

    for id <- ids, is_map_key(records, id), do: records[id]
  end

  @doc "Applies a change to `name` to the running agents that list it, from their next turn."
  @spec refresh_agents(t(), String.t()) :: :ok
  def refresh_agents(%__MODULE__{} = saved, name) do
    wardrik = fetch_wardrik(saved)
    ids = list_listing(wardrik, [name, "*"])
    _failed = Resolution.refresh(wardrik, ids)
    :ok
  end

  @doc "Returns `agents` by ID and name, of those the caller may read."
  @spec show_agents(t(), [AgentRecords.t()]) :: [map()]
  def show_agents(%__MODULE__{operations: %Operations{scope: scope}}, agents) do
    resources = Enum.map(agents, &{:agent, &1.id})
    allowed = Wardrik.Authorizer.filter_allowed(scope, resources, "agent.read")

    for agent <- agents,
        {:agent, agent.id} in allowed,
        do: %{"id" => agent.id, "name" => agent.name}
  end

  @doc "Records that `record` was saved, in the deployment's changes."
  @spec record_saved(t(), map()) :: :ok
  def record_saved(%__MODULE__{} = saved, record), do: record_change(saved, record, "saved")

  @doc "Records that `record` was removed, in the deployment's changes."
  @spec record_removed(t(), map()) :: :ok
  def record_removed(%__MODULE__{} = saved, record), do: record_change(saved, record, "removed")

  defp record_change(%__MODULE__{module: module} = saved, %{owner: owner, name: name}, change) do
    %Operations{scope: scope} = saved.operations
    {_action, resource} = module.use()
    noun = Atom.to_string(resource)

    Changes.record_deployment(%{scope | wardrik: fetch_wardrik(saved)},
      type: "#{noun}.#{change}",
      subject: module.kind() <> "/" <> name,
      data: %{noun => %{"name" => name}, "owner" => owner}
    )
  end

  defp list_listing(wardrik, tools) do
    for {id, definition} <- Definitions.all(wardrik),
        listed = Map.get(definition, "tools", []),
        Enum.any?(tools, &(&1 in listed)),
        do: id
  end
end
