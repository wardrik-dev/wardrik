defmodule WardrikDaemon.OwnedChannels do
  @moduledoc """
  The chat apps, such as Slack apps, that orgs and the deployment save while the daemon runs.

      operations = WardrikDaemon.Operations.new(daemon, scope)

      {:ok, %{"name" => "support"}} =
        WardrikDaemon.OwnedChannels.put(operations, %{
          "owner" => "acme",
          "name" => "support",
          "type" => "slack",
          "token" => "SLACK_BOT_TOKEN",
          "signing_secret" => "SLACK_SIGNING_SECRET",
          "domains" => %{"acme.com" => "acme"}
        })

    * An org's channel serves its agents. The deployment's channel serves every org's agents.
    * It takes the options of a channel in `config.yaml`. See `WardrikDaemon.Config.Channels`.
    * `token`, `signing_secret`, `app_token` and `client_secret` name secrets that the owner holds,
      in place of their values. The channel reads each one when it uses it, so a new secret takes
      effect at once.
    * An org's channel maps email domains and members only to that org, and has no `member_groups`. A
      binding can give a group a role in any org, so only the deployment's channel names groups.
    * A channel's name is in its address, such as `/v1/channels/support/events`, so one name is one
      channel in the whole deployment.
    * Saving a channel starts it on every node, and saving it again starts it again with what was
      saved. Removing it stops it. A channel that an agent lists in its `channels` isn't removed.

  `WardrikDaemon.Operations` checks who may call these functions.
  """

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Owned
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config
  alias WardrikDaemon.Operations
  alias WardrikDaemon.Owners
  alias WardrikDaemon.SavedTool
  alias WardrikDaemon.SavedTools

  require Logger

  @secrets %{
    "token" => :api_key,
    "signing_secret" => :signing_secret,
    "app_token" => :api_key,
    "client_secret" => :client_secret
  }

  @typedoc "Where saved channels run: the daemon's Wardrik and store, and the deployment's org."
  @type place() :: %{
          wardrik: atom(),
          store: Wardrik.Store.t(),
          org: String.t(),
          dashboard: String.t() | nil
        }

  @impl Wardrik.Owned
  def kind, do: "channels"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  defdelegate dump(channel), to: SavedTools

  @impl Wardrik.Format
  defdelegate load(version, data), to: SavedTools

  @doc "Returns the action and resource of these operations: `channel`, used by no other owner."
  @spec use() :: {String.t(), atom()}
  def use, do: {"channel.use", :channel}

  @doc """
  Lists the owner's channels. Those that `config.yaml` gives the owner come first, with only
  their name and type. Each lists the agents that list it, of those the caller may read.
  """
  @spec list(Operations.t(), String.t()) :: {:ok, map()}
  def list(%Operations{daemon: daemon} = operations, owner) do
    saved =
      daemon.wardrik
      |> Wardrik.Instance.fetch!()
      |> Owned.own(__MODULE__, owner)
      |> Enum.map(&show(operations, &1))

    {:ok, %{"channels" => list_declared(operations, owner) ++ saved}}
  end

  @doc """
  Saves the owner's channel `"name"`, or replaces it, and starts it on every node. The owner is an
  org or the deployment.
  """
  @spec put(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Operations{daemon: daemon} = operations, %{"owner" => owner, "name" => name} = input) do
    channel = %SavedTool{
      owner: owner,
      name: name,
      fields: Map.drop(input, ["owner", "name"]),
      references: %{}
    }

    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)

    with :ok <- check_owner(owner),
         :ok <- check_free(operations, channel),
         :ok <- check_secrets(wardrik, channel),
         {:ok, built} <- read(place(daemon), channel),
         :ok <- restart(daemon.wardrik, built),
         :ok <- Owned.put(wardrik, __MODULE__, channel) do
      record_change(operations, {channel, "saved"})
      {:ok, show(operations, channel)}
    end
  end

  @doc "Removes one of the owner's channels, unless an agent lists it, and stops it on every node."
  @spec remove(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(
        %Operations{daemon: daemon} = operations,
        %{"owner" => owner, "name" => name} = input
      ) do
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)

    with {:ok, channel} <- fetch(operations, input),
         :ok <- check_unlisted(operations, channel),
         :ok <- Owned.delete(wardrik, __MODULE__, owner, name) do
      stop(daemon.wardrik, name)
      record_change(operations, {channel, "removed"})
      {:ok, show(operations, channel)}
    end
  end

  @doc """
  Returns the saved channels in the shape of Wardrik's `:added_channels` option. A channel that no
  longer reads is logged and left out.
  """
  @spec list_started(place()) :: [{String.t(), {module(), keyword()}}]
  def list_started(place) do
    wardrik = Wardrik.Instance.fetch!(place.wardrik)

    for channel <- Owned.all(wardrik, __MODULE__),
        {:ok, built} <- [read_started(place, channel)],
        do: built
  end

  @doc "Returns the names of the saved channels."
  @spec list_names(Wardrik.t()) :: [String.t()]
  def list_names(wardrik), do: for(%{name: name} <- Owned.all(wardrik, __MODULE__), do: name)

  defp read_started(place, channel) do
    case read(place, channel) do
      {:ok, built} ->
        {:ok, built}

      {:error, error} ->
        Logger.warning("The saved channel #{channel.name} doesn't read: #{error.message}")
        :error
    end
  end

  defp read(place, %SavedTool{owner: owner, name: name, fields: fields}) do
    with {:ok, {adapter, opts}} <- Config.Channels.read_channel({name, fields}, serves(owner)),
         :ok <- check_members(owner, opts),
         :ok <- check_groups(owner, opts) do
      daemon = %{wardrik: place.wardrik, store: place.store}
      referred = refer(opts, owner) ++ [dashboard: place.dashboard]
      channels = [{name, {adapter, referred}}]
      [built] = WardrikDaemon.Direct.place(channels, daemon, place.org)
      {:ok, built}
    else
      {:error, message} -> {:error, Error.new(:invalid_request, message)}
    end
  end

  defp refer(opts, owner) do
    for {key, value} <- opts do
      if Map.has_key?(@secrets, Atom.to_string(key)),
        do: {key, {:secret, owner, value}},
        else: {key, value}
    end
  end

  defp check_members("deployment", _opts), do: :ok

  defp check_members(owner, opts) do
    {_module, identities} = Keyword.fetch!(opts, :identities)

    others =
      identities
      |> list_orgs()
      |> Enum.reject(&(&1 == owner))

    case others do
      [] ->
        :ok

      [other | _rest] ->
        {:error,
         "An org's channel maps members only to that org, and #{owner}'s maps some to #{other}."}
    end
  end

  defp check_groups("deployment", _opts), do: :ok

  defp check_groups(owner, opts) do
    {_module, identities} = Keyword.fetch!(opts, :identities)

    case Keyword.fetch!(identities, :member_groups) do
      [] ->
        :ok

      [_group | _rest] ->
        {:error,
         "An org's channel can't put its members in groups, and #{owner}'s does. Remove member_groups, " <>
           "and give each member's user a role under bindings in config.yaml."}
    end
  end

  defp list_orgs(identities) do
    people =
      identities
      |> Keyword.fetch!(:members)
      |> Map.values()
      |> Enum.map(&Owners.org/1)

    identities
    |> Keyword.fetch!(:domains)
    |> Map.values()
    |> Enum.concat(people)
  end

  defp serves("deployment"), do: "*"
  defp serves(org), do: org

  defp place(daemon),
    do: %{
      wardrik: daemon.wardrik,
      store: daemon.store,
      org: daemon.config.org,
      dashboard: Config.chat_url(daemon.config)
    }

  defp restart(instance, {name, _channel} = built) do
    _stopped = Wardrik.Channels.remove(instance, name)

    case Wardrik.Channels.add(instance, built) do
      :ok ->
        :erpc.multicast(Node.list(), __MODULE__, :start_node, [instance, built])

      {:error, message} ->
        {:error, Error.new(:invalid_request, message)}
    end
  end

  defp stop(instance, name) do
    _stopped = Wardrik.Channels.remove(instance, name)
    :erpc.multicast(Node.list(), Wardrik.Channels, :remove, [instance, name])
  end

  @doc false
  @spec start_node(atom(), {String.t(), {module(), keyword()}}) :: :ok | {:error, String.t()}
  def start_node(instance, {name, _channel} = built) do
    _stopped = Wardrik.Channels.remove(instance, name)
    Wardrik.Channels.add(instance, built)
  end

  defp check_owner(owner) do
    if owner == "deployment" or Owners.org?(owner),
      do: :ok,
      else:
        {:error,
         Error.new(
           :invalid_request,
           "A channel belongs to an org or the deployment, not #{owner}."
         )}
  end

  defp check_free(%Operations{daemon: daemon}, %{owner: owner, name: name}) do
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)

    declared =
      Enum.map(daemon.config.channels, fn {declared, _channel} -> to_string(declared) end)

    others =
      for %{name: ^name, owner: other} <- Owned.all(wardrik, __MODULE__),
          other != owner,
          do: other

    case {name in declared, others} do
      {true, _others} -> {:error, describe_taken(name, "the deployment's configuration")}
      {false, [other | _rest]} -> {:error, describe_taken(name, other)}
      {false, []} -> :ok
    end
  end

  defp describe_taken(name, holder),
    do:
      Error.new(
        :conflict,
        "#{holder} has a channel named #{name}, and a channel's name is the deployment's own. " <>
          "Use another name, such as #{name}-2."
      )

  defp check_secrets(wardrik, %{owner: owner, fields: fields}) do
    held =
      wardrik
      |> Wardrik.vault()
      |> Wardrik.Vault.list()

    missing =
      for {field, kind} <- @secrets,
          {:ok, secret} <- [Map.fetch(fields, field)],
          {owner, secret, kind} not in held,
          do: "#{secret} sealed as #{kind}, for #{field}"

    case missing do
      [] ->
        :ok

      [first | _rest] ->
        {:error, Error.new(:invalid_request, "#{owner} holds no secret #{first}.")}
    end
  end

  defp fetch(%Operations{daemon: daemon}, %{"owner" => owner, "name" => name}) do
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)

    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil -> {:error, describe_missing(daemon, {owner, name})}
      channel -> {:ok, channel}
    end
  end

  defp describe_missing(daemon, {owner, name}) do
    declared =
      Enum.map(daemon.config.channels, fn {declared, _channel} -> to_string(declared) end)

    if name in declared,
      do:
        Error.new(
          :invalid_request,
          "#{name} comes from config.yaml. To remove it, delete it from the file and restart."
        ),
      else: Error.new(:not_found, "#{owner} has no channel #{name}.")
  end

  defp check_unlisted(operations, %{name: name} = channel) do
    case list_agents(operations, channel) do
      [] ->
        :ok

      agents ->
        names = Enum.map_join(agents, ", ", & &1.name)

        {:error,
         Error.new(
           :conflict,
           "These agents list #{name} in their channels: #{names}. Remove it from them first."
         )}
    end
  end

  defp list_agents(%Operations{daemon: daemon}, %{owner: owner, name: name}) do
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)

    ids =
      for {id, %{"channels" => channels}} <- Definitions.all(wardrik),
          name in channels,
          do: id

    records = AgentRecords.fetch_many(daemon.store, ids)

    for id <- ids,
        %{org: org} = agent <- [records[id]],
        owner in ["deployment", org],
        do: agent
  end

  defp show(operations, %{owner: owner, name: name, fields: fields} = channel) do
    agents = list_agents(operations, channel)

    Map.merge(fields, %{
      "owner" => owner,
      "name" => name,
      "source" => "runtime",
      "agents" => show_agents(operations, agents)
    })
  end

  defp show_agents(operations, agents) do
    __MODULE__
    |> SavedTools.new(operations)
    |> SavedTools.show_agents(agents)
  end

  defp list_declared(%Operations{daemon: daemon} = operations, owner) do
    for {name, {adapter, opts}} <- daemon.config.channels,
        serves(owner) == Keyword.fetch!(opts, :owner) do
      channel = %{owner: owner, name: to_string(name)}
      agents = list_agents(operations, channel)

      %{
        "owner" => owner,
        "name" => to_string(name),
        "type" => Config.Channels.type(adapter),
        "source" => "config",
        "agents" => show_agents(operations, agents)
      }
    end
  end

  defp record_change(
         %Operations{daemon: daemon, scope: scope},
         {%{owner: owner, name: name}, change}
       ) do
    Wardrik.Operations.Changes.record_deployment(
      %{scope | wardrik: Wardrik.Instance.fetch!(daemon.wardrik)},
      type: "channel.#{change}",
      subject: "channels/" <> name,
      data: %{"channel" => %{"name" => name}, "owner" => owner}
    )
  end
end
