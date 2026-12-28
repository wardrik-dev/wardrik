defmodule WardrikDaemon.OwnedComputers do
  @moduledoc """
  The computers that orgs and people save for their agents while the daemon runs.

      operations = WardrikDaemon.Operations.new(daemon, scope)

      {:ok, %{"name" => "app"}} =
        WardrikDaemon.OwnedComputers.put(operations, %{
          "owner" => "acme",
          "name" => "app",
          "image" => "node:24-bookworm"
        })

    * An agent gets a saved computer's tools when its definition lists the computer's name in
      `tools`. Each tool is named `<computer>__<tool>`, such as `app__run`.
    * For each name, an agent gets its owner's computer. If its owner has none, it gets the one that
      another owner lets its owner use through `WardrikDaemon.Authorizer`'s `computer.use`. If there
      is none, it gets the deployment's.
    * A saved computer can't have the name of a tool in the deployment's configuration, such as one
      of `config.yaml`'s `computers`.
    * Its keys are API keys that its owner holds, whoever the agent works for.
    * Its credentials are tokens of the person that the agent works for. Each names an OAuth app that
      the computer's owner may use, or a credential that the deployment's broker answers.

  `WardrikDaemon.Operations` checks who may call these functions. The computers run in the process
  that `WardrikDaemon.Computers` starts.
  """

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format
  @behaviour Wardrik.Capability
  @behaviour WardrikDaemon.SavedTools

  alias Wardrik.Error
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias WardrikComputer.Template
  alias WardrikDaemon.Computers
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Sources
  alias WardrikDaemon.Operations
  alias WardrikDaemon.OwnerSources
  alias WardrikDaemon.SavedTool
  alias WardrikDaemon.SavedTools

  @use {"computer.use", :computer}
  @fields ~w(image setup directory cpus memory_gb network secrets)
  @prepared ~w(image setup directory cpus memory_gb network)

  @impl Wardrik.Owned
  def kind, do: "computers"

  @impl SavedTools
  def use, do: @use

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  defdelegate dump(computer), to: SavedTools

  @impl Wardrik.Format
  defdelegate load(version, data), to: SavedTools

  @impl Wardrik.Capability
  def tools(_context, %{computers: computers, template: template}),
    do: WardrikComputer.build_tools(computers, template, prefix: template.name <> "__")

  @impl SavedTools
  @doc """
  Lists the owner's computers. The deployment's include those that `config.yaml` names. Each lists
  the agents that use it, of those the caller may read.
  """
  @spec list(Operations.t(), String.t()) :: {:ok, map()}
  def list(%Operations{} = operations, owner) do
    tools = SavedTools.new(__MODULE__, operations)

    saved =
      tools
      |> SavedTools.fetch_wardrik()
      |> Owned.own(__MODULE__, owner)
      |> Enum.map(&SavedTools.show(tools, &1))

    {:ok, %{"computers" => list_declared(tools, owner) ++ saved}}
  end

  @impl SavedTools
  @doc """
  Saves the owner's computer `"name"`, or replaces it. Running agents that use the computer apply the
  new version from their next turn. A computer that an agent already started keeps its image and setup.
  """
  @spec put(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Operations{} = operations, %{"owner" => owner, "name" => name} = input) do
    tools = SavedTools.new(__MODULE__, operations)
    wardrik = SavedTools.fetch_wardrik(tools)
    fields = Map.take(input, @fields)

    with :ok <- SavedTools.check_free(tools, name),
         :ok <- check_secrets(fields),
         {:ok, template} <- read_template(name, fields),
         {:ok, references} <- check_sources(OwnerSources.new(wardrik, owner), template.secrets),
         computer = %SavedTool{owner: owner, name: name, fields: fields, references: references},
         :ok <- Owned.put(wardrik, __MODULE__, computer) do
      SavedTools.record_saved(tools, computer)
      :ok = SavedTools.refresh_agents(tools, name)
      {:ok, SavedTools.show(tools, computer)}
    end
  end

  @doc """
  Prepares the owner's computer `"name"` in `input`, so that an agent's first command on it starts
  in seconds. It waits while the computer's setup runs, which can take minutes. Returns the
  computer's entry from `list/2`. If the setup fails, the error says which command failed and what
  it printed. Preparing it again returns at once, and a second call while one runs waits for the
  same setup.
  """
  @spec prepare(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def prepare(%Operations{} = operations, %{"owner" => owner, "name" => name}) do
    wardrik =
      __MODULE__
      |> SavedTools.new(operations)
      |> SavedTools.fetch_wardrik()

    computers = Computers.name(wardrik.name)

    with {:ok, %{"computers" => listed}} <- list(operations, owner),
         {:ok, computer} <- find_listed(listed, owner, name),
         {:ok, template} <- read_template(name, Map.take(computer, @prepared)) do
      computers
      |> WardrikComputer.prepare(template)
      |> show_prepared(computer)
    end
  end

  defp find_listed(listed, owner, name) do
    case Enum.find(listed, &(&1["name"] == name)) do
      nil -> {:error, Error.new(:not_found, "#{owner} has no computer called #{name}.")}
      computer -> {:ok, computer}
    end
  end

  defp show_prepared(:ok, computer), do: {:ok, computer}
  defp show_prepared({:error, message}, _computer), do: {:error, Error.new(:unavailable, message)}

  @impl SavedTools
  @doc "Removes one of the owner's computers, unless an agent uses it. Returns the computer as it was."
  @spec remove(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Operations{} = operations, %{"owner" => owner, "name" => name} = input) do
    tools = SavedTools.new(__MODULE__, operations)
    wardrik = SavedTools.fetch_wardrik(tools)

    with {:ok, computer} <- SavedTools.fetch(tools, input),
         :ok <- SavedTools.check_unused(tools, computer),
         :ok <- Owned.delete(wardrik, __MODULE__, owner, name) do
      SavedTools.record_removed(tools, computer)
      :ok = SavedTools.refresh_agents(tools, name)
      {:ok, SavedTools.show(tools, computer)}
    end
  end

  @doc """
  Returns the saved computers that `principal`'s agents may use, by name, in the shape that
  `Wardrik.Resolved`'s `:capabilities` takes. It leaves out a name that more than one other owner
  offers, and a name that the deployment's configuration now uses.
  """
  @spec list_reached(Wardrik.t(), Principal.t()) :: %{String.t() => {module(), map()}}
  def list_reached(wardrik, principal) do
    saved = Owned.all(wardrik, __MODULE__)
    computers = Computers.name(wardrik.name)

    for {name, named} <- Enum.group_by(saved, & &1.name),
        not Map.has_key?(wardrik.capabilities, name),
        %{} = computer <- [Owned.choose(wardrik, principal, named, @use)],
        {:ok, template} <- [build_template(wardrik, computer)],
        into: %{},
        do: {name, {__MODULE__, %{computers: computers, template: template}}}
  end

  defp build_template(wardrik, %{owner: owner, name: name} = computer) do
    sources = OwnerSources.new(wardrik, owner)

    with {:ok, template} <- read_template(name, computer.fields) do
      referred = Sources.refer(template.secrets, computer.references)
      secrets = OwnerSources.give_keys(sources, referred)

      {:ok, %{template | secrets: secrets}}
    end
  end

  defp check_sources(sources, secrets), do: OwnerSources.check(sources, Map.values(secrets))

  defp read_template(name, fields) do
    secrets = Map.get(fields, "secrets", [])
    sources = Map.new(secrets, &Map.pop!(&1, "name"))

    case Config.Computers.read_template(name, Map.put(fields, "secrets", sources)) do
      {:ok, opts} -> {:ok, Template.new!(name, opts)}
      {:error, message} -> {:error, Error.new(:invalid_request, message)}
    end
  end

  defp check_secrets(fields) do
    names =
      fields
      |> Map.get("secrets", [])
      |> Enum.map(& &1["name"])

    case names -- Enum.uniq(names) do
      [] ->
        :ok

      [name | _rest] ->
        {:error, Error.new(:invalid_request, "secrets names #{name} more than once.")}
    end
  end

  @impl SavedTools
  @doc false
  def noun, do: "computer"

  @impl SavedTools
  @doc false
  def list_declared_names(%Operations{daemon: daemon}),
    do: Enum.map(daemon.config.computers.templates, fn {declared, _value} -> declared end)

  defp list_declared(%SavedTools{operations: %Operations{daemon: daemon}} = tools, "deployment") do
    names =
      daemon.config
      |> Config.list_references()
      |> Map.new(fn {name, reference} -> {reference, name} end)

    for {name, opts} <- daemon.config.computers.templates do
      secrets = Sources.refer(opts[:secrets], names)
      agents = SavedTools.list_agents(tools, name)

      opts
      |> Keyword.put(:secrets, Enum.map(secrets, &show_secret/1))
      |> Map.new(fn {key, value} -> {Atom.to_string(key), show_value(value)} end)
      |> Map.merge(%{"owner" => "deployment", "name" => name, "source" => "config"})
      |> Map.put("agents", SavedTools.show_agents(tools, agents))
    end
  end

  defp list_declared(_tools, _owner), do: []

  defp show_secret({variable, {source, name}}),
    do: %{"name" => variable, Atom.to_string(source) => name}

  defp show_value(:open), do: "open"
  defp show_value(value), do: value
end
