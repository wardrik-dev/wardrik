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
      `tools`. Each tool is named `<computer>__<tool>`, as `app__run`.
    * For each name, an agent gets its owner's computer. If its owner has none, it gets the one that
      another owner lets its owner use, as `WardrikDaemon.Authorizer` allows `computer.use`. If there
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

  alias Wardrik.Credentials.Broker
  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.OAuth.Apps
  alias Wardrik.Operations.Changes
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Resolution
  alias WardrikComputer.Template
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Allowed
  alias WardrikDaemon.Computers
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Sources
  alias WardrikDaemon.Operations
  alias WardrikDaemon.OwnerKeys

  @use {"computer.use", :computer}
  @reserved "files"
  @fields ~w(image setup directory cpus memory_gb network secrets)

  @impl Wardrik.Owned
  def kind, do: "computers"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%{owner: owner, name: name, fields: fields, references: references}),
    do: %{"owner" => owner, "name" => name, "fields" => fields, "references" => references}

  @impl Wardrik.Format
  def load(1, %{
        "owner" => owner,
        "name" => name,
        "fields" => fields,
        "references" => references
      }),
      do: {:ok, %{owner: owner, name: name, fields: fields, references: references}}

  @impl Wardrik.Capability
  def tools(_context, %{computers: computers, template: template}),
    do: WardrikComputer.build_tools(computers, template, prefix: template.name <> "__")

  @doc """
  Lists the owner's computers. The deployment's include those that `config.yaml` names. Each lists
  the agents that use it, of those the caller may read.
  """
  @spec list(Operations.t(), String.t()) :: {:ok, map()}
  def list(%Operations{} = operations, owner) do
    saved =
      operations
      |> fetch_wardrik()
      |> Owned.own(__MODULE__, owner)
      |> Enum.map(&show_saved(operations, &1))

    {:ok, %{"computers" => list_declared(operations, owner) ++ saved}}
  end

  @doc """
  Saves the owner's computer `"name"`, or replaces it. Running agents that use the computer apply the
  new version from their next turn. A computer that an agent already started keeps its image and setup.
  """
  @spec put(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Operations{} = operations, %{"owner" => owner, "name" => name} = input) do
    wardrik = fetch_wardrik(operations)
    fields = Map.take(input, @fields)

    with :ok <- check_free(wardrik, name),
         :ok <- check_secrets(fields),
         {:ok, template} <- read_template(name, fields),
         :ok <- check_keys(wardrik, owner, template.secrets),
         {:ok, references} <- find_references(wardrik, owner, template.secrets),
         computer = %{owner: owner, name: name, fields: fields, references: references},
         :ok <- Owned.put(wardrik, __MODULE__, computer) do
      record_change(operations, "computer.saved", computer)
      :ok = refresh_agents(wardrik, name)
      {:ok, show_saved(operations, computer)}
    end
  end

  @doc "Removes one of the owner's computers, unless an agent uses it. Returns the computer as it was."
  @spec remove(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Operations{} = operations, %{"owner" => owner, "name" => name}) do
    wardrik = fetch_wardrik(operations)

    with {:ok, computer} <- fetch(operations, owner, name),
         :ok <- check_unused(operations, computer),
         :ok <- Owned.delete(wardrik, __MODULE__, owner, name) do
      record_change(operations, "computer.removed", computer)
      :ok = refresh_agents(wardrik, name)
      {:ok, show_saved(operations, computer)}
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
    keys = {OwnerKeys, wardrik: wardrik.name, owner: owner}

    with {:ok, template} <- read_template(name, computer.fields) do
      secrets =
        template.secrets
        |> Sources.refer(computer.references)
        |> Map.new(&give_keys(&1, keys))

      {:ok, %{template | secrets: secrets}}
    end
  end

  defp give_keys({variable, {:key, name}}, keys), do: {variable, {:key, name, keys}}
  defp give_keys(secret, _keys), do: secret

  defp read_template(name, fields) do
    secrets = Map.get(fields, "secrets", [])
    sources = Map.new(secrets, &Map.pop!(&1, "name"))

    case Config.Computers.read_template(name, Map.put(fields, "secrets", sources)) do
      {:ok, opts} -> {:ok, Template.new!(name, opts)}
      {:error, message} -> {:error, Error.new(:invalid_request, message)}
    end
  end

  defp check_free(wardrik, name) do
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

  defp check_keys(wardrik, owner, secrets) do
    vault = Wardrik.vault(wardrik)
    held = for {^owner, name, :api_key} <- Wardrik.Vault.list(vault), do: name

    case for({_variable, {:key, name}} <- secrets, name not in held, do: name) do
      [] ->
        :ok

      [name | _rest] ->
        {:error,
         Error.new(:invalid_request, "#{owner} holds no secret #{name} sealed as an api_key.")}
    end
  end

  defp find_references(wardrik, owner, secrets) do
    names = for {_variable, {:credential, name}} <- secrets, uniq: true, do: name

    Enum.reduce_while(names, {:ok, %{}}, fn name, {:ok, references} ->
      case find_reference(wardrik, owner, name) do
        {:ok, reference} -> {:cont, {:ok, Map.put(references, name, reference)}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp find_reference(wardrik, owner, name) do
    if Broker.answers?(wardrik, name),
      do: {:ok, name},
      else: find_app(wardrik, owner, name)
  end

  defp find_app(wardrik, owner, name) do
    case Apps.choose(wardrik, %Principal{id: owner}, name) do
      %{} = app ->
        {:ok, Apps.reference(app)}

      _none ->
        {:error,
         Error.new(
           :invalid_request,
           "#{owner} has no OAuth app #{name}, and the deployment has no broker that answers it."
         )}
    end
  end

  defp fetch(operations, owner, name) do
    wardrik = fetch_wardrik(operations)

    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil -> {:error, describe_missing(operations, owner, name)}
      computer -> {:ok, computer}
    end
  end

  defp describe_missing(%Operations{daemon: daemon}, owner, name) do
    declared = Enum.map(daemon.config.computers.templates, fn {declared, _opts} -> declared end)

    if owner == Owned.deployment() and name in declared,
      do:
        Error.new(
          :invalid_request,
          "#{name} comes from config.yaml. To remove it, delete it from the file and reload."
        ),
      else: Error.new(:not_found, "#{owner} has no computer #{name}.")
  end

  defp check_unused(operations, %{name: name} = computer) do
    case list_users(operations, computer) do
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

  defp list_users(%Operations{daemon: daemon} = operations, %{owner: owner, name: name}) do
    wardrik = fetch_wardrik(operations)
    named = for %{name: ^name} = computer <- Owned.all(wardrik, __MODULE__), do: computer

    for agent <- list_agents(daemon.store, wardrik, name),
        match?(
          %{owner: ^owner},
          Owned.choose(wardrik, %Principal{id: agent.owner}, named, @use)
        ),
        do: agent
  end

  defp list_agents(store, wardrik, name) do
    for id <- list_listing(wardrik, [name]),
        {:ok, agent} <- [AgentRecords.fetch(store, id)],
        do: agent
  end

  defp refresh_agents(wardrik, name) do
    ids = list_listing(wardrik, [name, "*"])
    _failed = Resolution.refresh(wardrik, ids)
    :ok
  end

  defp list_listing(wardrik, tools) do
    for id <- Definitions.ids(wardrik),
        {:ok, definition} <- [Definitions.fetch(wardrik, id)],
        listed = Map.get(definition, "tools", []),
        Enum.any?(tools, &(&1 in listed)),
        do: id
  end

  defp list_declared(%Operations{daemon: daemon} = operations, "deployment") do
    wardrik = fetch_wardrik(operations)

    names =
      daemon.config
      |> Config.list_references()
      |> Map.new(fn {name, reference} -> {reference, name} end)

    for {name, opts} <- daemon.config.computers.templates do
      secrets = Sources.refer(opts[:secrets], names)
      agents = list_agents(daemon.store, wardrik, name)

      opts
      |> Keyword.put(:secrets, Enum.map(secrets, &show_secret/1))
      |> Map.new(fn {key, value} -> {Atom.to_string(key), show_value(value)} end)
      |> Map.merge(%{"owner" => "deployment", "name" => name, "source" => "config"})
      |> Map.put("agents", show_agents(operations, agents))
    end
  end

  defp list_declared(_operations, _owner), do: []

  defp show_secret({variable, {source, name}}),
    do: %{"name" => variable, Atom.to_string(source) => name}

  defp show_value(:open), do: "open"
  defp show_value(value), do: value

  defp show_saved(operations, %{owner: owner, name: name, fields: fields} = computer) do
    users = list_users(operations, computer)

    Map.merge(fields, %{
      "owner" => owner,
      "name" => name,
      "source" => "runtime",
      "agents" => show_agents(operations, users)
    })
  end

  defp show_agents(%Operations{scope: scope}, agents) do
    for agent <- agents,
        Allowed.check_authorized(scope, "agent.read", {:agent, agent.id}) == :ok,
        do: %{"id" => agent.id, "name" => agent.name}
  end

  defp record_change(%Operations{scope: scope} = operations, type, %{owner: owner, name: name}) do
    Changes.record_deployment(%{scope | wardrik: fetch_wardrik(operations)},
      type: type,
      subject: "computers/" <> name,
      data: %{"computer" => %{"name" => name}, "owner" => owner}
    )
  end

  defp fetch_wardrik(%Operations{daemon: daemon}), do: Wardrik.Instance.fetch!(daemon.wardrik)
end
