defmodule WardrikDaemon.Doctor.Agents do
  @moduledoc false

  import WardrikDaemon.Doctor, only: [pluralize: 2]

  alias WardrikDaemon.AgentFile
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Policies

  @doc """
  Returns a check for each file that doesn't read, or one saying they all did. `instance` names the
  Wardrik whose saved notify targets, servers and channels the files may name. One that isn't
  running gives them only those in `config.yaml`.
  """
  @spec check(Config.t(), Dirs.t(), atom()) :: [WardrikDaemon.Doctor.check()]
  def check(config, dirs, instance) do
    path = Dirs.config(dirs, "policies")

    case Policies.read(path) do
      {:ok, policies} -> agents(config, dirs, policies, instance)
      {:error, why} -> [{:fail, "agents", why}]
    end
  end

  defp agents(config, dirs, policies, instance) do
    files =
      dirs
      |> Dirs.config("agents")
      |> Path.join("*.md")
      |> Path.wildcard()
      |> Enum.sort()

    store = Wardrik.Store.ETS.new(name: :"wardrik doctor #{System.unique_integer([:positive])}")
    ulid = if Process.whereis(WardrikDaemon.ULID), do: [], else: [WardrikDaemon.ULID]

    # A command has no tree. This is stopped once the agent files are checked.
    # credo:disable-for-lines:2 Wardrik.Credo.Check.SupervisedProcesses
    {:ok, running} =
      Supervisor.start_link([{Wardrik.Store, store} | ulid], strategy: :one_for_one)

    wardrik = wardrik(config, policies, store, instance)

    schema =
      "agent_definition"
      |> WardrikProtocol.schema()
      |> JSV.build!()

    records = Wardrik.Store.scope(store, "wardrik_daemon")
    read = for path <- files, do: {path, record(records, AgentFile.read(path, config))}
    failures = Enum.flat_map(read, &unread(&1, records, wardrik, schema))
    :ok = Supervisor.stop(running)

    report(failures, files, policies) ++ suggest_zone(config, read)
  end

  defp report([], files, policies),
    do: [
      {:ok, "agents",
       "#{pluralize(length(files), "agent file")} and #{pluralize(map_size(policies), "policy")} read"}
    ]

  defp report(failures, _files, _policies), do: failures

  defp suggest_zone(config, read) do
    zones =
      for {_path, {:ok, _record, definition}} <- read,
          %{"timezone" => zone} <- Map.get(definition, "triggers", []),
          uniq: true,
          do: zone

    config.wardrik
    |> Keyword.get(:timezone, "Etc/UTC")
    |> describe_zones(zones)
  end

  defp describe_zones("Etc/UTC", [zone]) when zone != "Etc/UTC",
    do: [
      {:warn, "timezone",
       "every trigger that sets a time zone uses #{zone}, but the deployment's is Etc/UTC. Set timezone: #{zone} in config.yaml or on the dashboard's Settings page, so agents, the triggers that set none and the dashboard use it too"}
    ]

  defp describe_zones(_timezone, _zones), do: []

  # Each file has a name of its own, so none is taken.
  defp record(records, {:ok, agent, definition}) do
    {:ok, record} =
      AgentRecords.create(records, owner: agent.owner, name: agent.name, source: :file)

    {:ok, record, definition}
  end

  defp record(_records, {:error, why}), do: {:error, why}

  defp unread({path, read}, records, wardrik, schema) do
    with {:ok, record, definition} <- read,
         {:ok, definition} <- AgentRecords.replace_shared_names(records, record.org, definition),
         {:ok, _valid} <- valid(definition, schema),
         {:ok, _opts} <- Wardrik.Resolution.resolve(wardrik, record.id, definition) do
      []
    else
      {:error, %Wardrik.Error{message: message}} ->
        [{:fail, "agents", "#{Path.basename(path)}: #{message}"}]

      {:error, why} ->
        [{:fail, "agents", "#{Path.basename(path)}: #{why}"}]
    end
  end

  # Resolves with the daemon's steps, but nothing is installed in a channel here, so nothing's
  # looked up.
  defp resolving(config, policies, store, instance) do
    %{
      org: config.org,
      orgs: config.orgs,
      policies: policies,
      wardrik: instance,
      config: %{config | channels: []},
      store: Wardrik.Store.scope(store, "wardrik_daemon")
    }
  end

  defp valid(definition, schema) do
    case JSV.validate(definition, schema) do
      {:ok, valid} ->
        {:ok, valid}

      {:error, error} ->
        {:error, %Wardrik.Error{type: :invalid_request, message: Exception.message(error)}}
    end
  end

  defp wardrik(config, policies, store, instance) do
    daemon = Wardrik.Store.scope(store, "wardrik_daemon")

    Wardrik.new(
      name: WardrikDaemon.Doctor,
      store: store,
      capabilities:
        WardrikDaemon.Capabilities.all(%{
          wardrik: WardrikDaemon.Doctor,
          store: daemon,
          orgs: %{org: config.org, orgs: config.orgs, policies: policies},
          config: config,
          dirs: nil,
          env: %{},
          web: nil
        }) ++
          WardrikDaemon.Harnesses.capabilities(WardrikDaemon.Doctor, daemon, config) ++
          WardrikDaemon.Rest.capabilities(WardrikDaemon.Doctor, daemon, config) ++
          WardrikDaemon.Computers.capabilities(WardrikDaemon.Doctor, daemon, config),
      tool_sets: WardrikDaemon.ToolSets.all(),
      mcp: config.mcp,
      channels: config.channels,
      notify: config.notify,
      defaults: config.defaults,
      endpoints: config.endpoints,
      policies: Map.to_list(policies),
      authorizer: {WardrikDaemon.Authorizer, %{access: config.access, store: daemon}},
      resolver: {WardrikDaemon.Resolver, resolving(config, policies, store, instance)}
    )
  end
end
