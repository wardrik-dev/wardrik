defmodule WardrikDaemon.Running do
  @moduledoc """
  Runs the daemon once its store is up. `WardrikDaemon.Server` starts it.

  It reads `config.yaml`, `policies/` and `workflows/`, then starts two groups:

    1. Extensions, each on its own: `WardrikBrave`, for `web_search`, `WardrikGateway`, which every
       model call goes through, `WardrikACP`,
       `WardrikDaemon.Rest`, which reads `rest`'s APIs, `WardrikComputer`, which runs the computers
       agents work in, `WardrikDaemon.EventWebhook`, if `events` is set, and
       `WardrikDaemon.BrokerServers`, if `broker` is set. Agents look each up by name, so one that
       crashes restarts alone.
    2. Wardrik, with `WardrikDaemon.Authorizer`, and what restarts with it:
        * `WardrikDaemon.Pairings`.
        * `WardrikDaemon.Web.Endpoint`, the dashboard, unless `web.enabled` is `false`. Before it
          starts the `Phoenix.PubSub` that file uploads need.
        * A step that makes the token for the `wardrik` command and writes it to `cli_token`. Making
          a new token revokes the last, so it comes before the port opens. A command sent on the
          last token would lose its stream.
        * `WardrikDaemon.Password`, if the environment gives a password. It sets the admin's first
          password, also before the port opens.
        * `WardrikDaemon.HTTP`. Tool workers connected to it offer their tools to Wardrik. Nodes of
          a cluster share its port; see `WardrikDaemon.Cluster`.
        * A task that starts added MCP servers, defines the agents, and emits
          `[:wardrik_daemon, :started]`.

  It reads `config.yaml` with the settings saved on the dashboard. See `WardrikDaemon.SavedConfig`.
  An edit to the file can make the saved settings wrong. It then starts without them and logs why,
  so that someone can correct them on the dashboard.

  A reload that finds `config.yaml`, `policies/`, `workflows/` or the saved settings changed
  restarts it. If they don't read, it keeps running and the reload says why.
  """

  use Supervisor

  alias Wardrik.Principal
  alias WardrikDaemon.Agents
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Runners
  alias WardrikDaemon.ConfigEditor
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.EventWebhook
  alias WardrikDaemon.Health
  alias WardrikDaemon.ModelGateway
  alias WardrikDaemon.Password
  alias WardrikDaemon.Policies
  alias WardrikDaemon.SavedConfig
  alias WardrikDaemon.Workflows

  require Logger

  @doc "Starts it, with the options `WardrikDaemon.Server` passes."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    name = running(opts[:name])
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Has the daemon `name` on this node read its configuration and its agents' files again. If only the
  settings under `models` changed, the daemon applies them as it runs. If another setting changed, it
  restarts what runs, and returns at once. Each tool worker under `workers` lists its tools again.
  """
  @spec reload(atom()) :: [String.t()]
  def reload(name) do
    problems =
      name
      |> Wardrik.Instance.fetch!()
      |> Wardrik.Declarations.reload()

    :ok = Wardrik.Workers.Endpoint.list_again(name)
    problems
  end

  defp restart(name) do
    running = running(name)
    # It stops the tree that would supervise it.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    _stopper = spawn(fn -> Supervisor.stop(running, :shutdown) end)
    :ok
  end

  @doc """
  Returns whether `daemon`, as `WardrikDaemon.HTTP` holds it, has defined its agents and can read
  its store. A store that doesn't answer raises.
  """
  @spec ready?(%{wardrik: atom(), store: Wardrik.Store.t()}) :: boolean()
  def ready?(%{wardrik: name, store: store}) do
    _read = Wardrik.Store.lookup(store, "agent files")

    name
    |> Module.concat(Serving)
    |> Supervisor.which_children()
    |> Enum.any?(&match?({:started, :undefined, _type, _modules}, &1))
  end

  @impl Supervisor
  def init(opts) do
    %{name: name, dirs: dirs, env: env, store: store, keys: keys, docs: docs} = Map.new(opts)

    vault = build_sealed_vault(store, keys)
    daemon = Wardrik.Store.scope(store, "wardrik_daemon")

    editor = %ConfigEditor{
      wardrik: name,
      store: daemon,
      dirs: dirs,
      read_config: &Config.read(dirs, env, vault, &1)
    }

    health = %Health{wardrik: name, dirs: dirs, env: env, store: daemon, vault: vault}
    read = fn -> read(editor) end
    {config, policies, workflows} = started = WardrikDaemon.ok!(read.())
    orgs = %{org: config.org, orgs: config.orgs, policies: policies}
    gateway = gateway(name)
    read_password = Password.read_env(env)
    password = WardrikDaemon.ok!(read_password)
    web = if config.web[:enabled], do: WardrikDaemon.Web.key(keys)
    events = event_webhooks(name, {config.events, vault})

    own = %{
      wardrik: name,
      store: daemon,
      orgs: orgs,
      config: config,
      dirs: dirs,
      env: env,
      web: web,
      docs: docs,
      editor: editor,
      health: health
    }

    agents = [
      wardrik: name,
      dir: Dirs.config(dirs, "agents"),
      config: config,
      restart: fn -> restart(name, read.(), started) end,
      store: daemon
    ]

    wardrik =
      Wardrik.new(
        [
          name: name,
          capabilities:
            WardrikDaemon.Capabilities.all(own) ++
              WardrikDaemon.Harnesses.capabilities(name, daemon, config) ++
              WardrikDaemon.Rest.capabilities(name, daemon, config) ++
              WardrikDaemon.Computers.capabilities(name, daemon, config) ++
              (opts[:capabilities] || []),
          tool_sets: WardrikDaemon.ToolSets.all(),
          host_operations: {WardrikDaemon.HostOperations, own},
          store: store,
          vault_keys: keys,
          mcp: config.mcp,
          workers: build_workers(config, name, daemon),
          channels:
            config.channels
            |> link_dashboard(Config.chat_url(config))
            |> WardrikDaemon.Direct.place(%{wardrik: name, store: daemon}, config.org),
          added_channels: fn ->
            WardrikDaemon.OwnedChannels.list_started(%{
              wardrik: name,
              store: daemon,
              org: config.org,
              dashboard: Config.chat_url(config)
            })
          end,
          notify: config.notify,
          sinks: [{WardrikDaemon.AgentRecords.Cleanup, store: daemon} | events],
          defaults: config.defaults,
          prices: config.prices,
          model_options: config.model_options,
          endpoints: config.endpoints,
          middleware: [{WardrikGateway, gateway}],
          policies: Map.to_list(policies),
          workflows: Map.to_list(workflows),
          runners:
            Runners.build(config.computers.runners, %{
              root: Dirs.data_home(dirs, "runs"),
              computers: WardrikDaemon.Computers.name(name)
            }),
          resolver:
            {WardrikDaemon.Resolver,
             Map.merge(orgs, %{wardrik: name, config: config, store: daemon})},
          key_source: {WardrikDaemon.Keys, wardrik: name, deployment: config.deployment_keys},
          authorizer:
            {WardrikDaemon.Authorizer, %{access: config.access, store: daemon, orgs: orgs}},
          trusted_workers: config.http[:trusted_workers],
          egress: WardrikDaemon.Egress.check(config),
          directory: {WardrikDaemon.AgentNames, %{store: daemon, org: config.org}},
          declarations: {Agents, agents}
        ] ++ config.wardrik ++ oauth(config, %{wardrik: name, config: config, store: daemon})
      )

    extensions =
      [
        {WardrikBrave,
         name: WardrikDaemon.Capabilities.brave(name),
         api_key: config.brave,
         key_help: WardrikDaemon.Capabilities.brave_help()},
        {ModelGateway, name: gateway, read: read, config: config},
        {WardrikACP,
         name: WardrikDaemon.Harnesses.acp(name),
         worktrees: Dirs.data_home(dirs, "worktrees"),
         checkouts: config.checkouts,
         harnesses: config.harnesses},
        {WardrikDaemon.Rest,
         name: WardrikDaemon.Rest.name(name),
         apis: config.rest,
         dir: dirs.config,
         egress: WardrikDaemon.Egress.check(config)},
        WardrikDaemon.Computers.child(name, config, vault: vault)
      ] ++ events ++ build_broker_servers(config, name)

    http =
      [
        wardrik: name,
        authenticator: {WardrikDaemon.Authenticator, daemon},
        store: daemon,
        orgs: orgs,
        config: config,
        web: web,
        docs: docs,
        editor: editor,
        health: health,
        port: config.http[:port],
        ip: config.http[:ip]
      ] ++ build_cluster_opts(config.cluster) ++ drain(opts[:shutdown_timeout])

    surfaces =
      [{WardrikDaemon.Pairings, name: WardrikDaemon.Pairings.name(name)}] ++
        dashboard(web, own) ++
        [
          {CLIToken,
           store: daemon, path: Dirs.data_home(dirs, "cli_token"), url: Config.url(config)}
        ] ++
        for(given <- password, do: {Password, store: daemon, password: given}) ++
        [{WardrikDaemon.HTTP, http}]

    started = %{
      id: :started,
      start: {Task, :start_link, [fn -> start(agents, config) end]},
      restart: :transient
    }

    serving = [
      {Wardrik, wardrik},
      supervisor(name, Surfaces, surfaces, :one_for_one),
      started
    ]

    children = [
      supervisor(name, Extensions, extensions, :one_for_one),
      supervisor(name, Serving, serving, :rest_for_one)
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp build_workers(config, name, store) do
    for {worker, opts} <- config.workers do
      actor = "workers/" <> worker
      {:ok, scope} = WardrikDaemon.Authenticator.worker_scope(store, name, opts[:subject], actor)
      secrets = Enum.map(opts[:secrets], &{:secret, &1})

      # reach:disable-next-line unsafe_atom_creation -- a worker name is an option key, one per worker config.yaml names
      key = String.to_atom(worker)

      {key,
       [
         url: opts[:url],
         secret: secrets,
         scope: scope,
         authenticator: {WardrikDaemon.Authenticator, store}
       ]}
    end
  end

  defp build_broker_servers(%{wardrik: wardrik}, name) do
    if wardrik[:broker], do: [{WardrikDaemon.BrokerServers, wardrik: name}], else: []
  end

  defp supervisor(name, part, children, strategy) do
    options = [name: Module.concat(name, part), strategy: strategy]
    %{id: part, type: :supervisor, start: {Supervisor, :start_link, [children, options]}}
  end

  defp running(name), do: Module.concat(name, Running)

  defp gateway(name), do: Module.concat(name, Gateway)

  defp event_webhooks(_name, {nil, _vault}), do: []

  defp event_webhooks(name, {opts, vault}) do
    webhook = Module.concat(name, EventWebhook)
    [{EventWebhook, [name: webhook, vault: vault] ++ opts}]
  end

  defp dashboard(nil, _daemon), do: []

  defp dashboard(key, daemon),
    do: [
      {Phoenix.PubSub, name: WardrikDaemon.Web.PubSub},
      {
        WardrikDaemon.Web.Endpoint,
        # WardrikDaemon.HTTP forwards requests to it. It doesn't open its own port.
        secret_key_base: key,
        daemon: daemon,
        server: false,
        pubsub_server: WardrikDaemon.Web.PubSub,
        live_view: [signing_salt: "wardrik web live"],
        render_errors: [formats: [html: WardrikDaemon.Web.ErrorHTML], layout: false]
      }
    ]

  defp drain(nil), do: []
  defp drain(timeout), do: [thousand_island_options: [shutdown_timeout: timeout]]

  # Nodes on one machine share the HTTP API's port.
  defp build_cluster_opts(nil), do: []
  defp build_cluster_opts(_cluster), do: [retry: :timer.seconds(5)]

  @doc "Returns a `t:WardrikDaemon.Config.vault/0` that reads the deployment's secrets from `store` with `keys`."
  @spec build_sealed_vault(Wardrik.Store.t(), [String.t()]) :: Config.vault()
  def build_sealed_vault(store, keys) do
    fn name ->
      case Wardrik.Vault.read(store, %Principal{id: "deployment"}, name, keys: keys) do
        {:ok, value} -> {:ok, value}
        {:error, _reason} -> :error
      end
    end
  end

  defp read(editor) do
    policies = Dirs.config(editor.dirs, "policies")
    workflows = Dirs.config(editor.dirs, "workflows")

    with {:ok, config} <- read_config(editor),
         {:ok, policies} <- Policies.read(policies),
         {:ok, workflows} <- Workflows.read(workflows),
         do: {:ok, {config, policies, workflows}}
  end

  defp read_config(editor) do
    saved = SavedConfig.read(editor.store)

    with {:error, why} <- editor.read_config.(saved),
         {:ok, config} <- editor.read_config.(%{}) do
      warning = "the settings saved on the dashboard aren't used, because #{why}"
      {:ok, %{config | warnings: [warning | config.warnings]}}
    end
  end

  defp restart(name, {:ok, {config, _policies, _workflows} = now}, started) do
    if drop_model_settings(now) == drop_model_settings(started),
      do: configure_models(name, config),
      else: restart_changed(name)
  end

  defp restart(_name, {:error, why}, _started),
    do: {:error, "kept config.yaml, policies/ and workflows/ as they read at start. #{why}"}

  defp drop_model_settings({config, policies, workflows}),
    do: {Map.drop(config, [:prices, :model_options, :endpoints, :gateway]), policies, workflows}

  defp configure_models(name, config) do
    :ok =
      name
      |> gateway()
      |> ModelGateway.configure(config)

    :ok =
      Wardrik.configure(name,
        prices: config.prices,
        model_options: config.model_options,
        endpoints: config.endpoints
      )

    {:ok, :unchanged}
  end

  defp restart_changed(name) do
    Logger.info(
      "The deployment restarts to read config.yaml, policies/, workflows/ and saved settings as they are now."
    )

    :ok = restart(name)
    {:ok, :restarting}
  end

  defp link_dashboard(channels, dashboard) do
    for {name, {adapter, opts}} <- channels, do: {name, {adapter, opts ++ [dashboard: dashboard]}}
  end

  defp oauth(%Config{oauth: nil}, _daemon), do: []

  # config.yaml's providers are the deployment's apps, which Wardrik.OAuth.Apps gives.
  defp oauth(%Config{oauth: oauth}, _daemon), do: [oauth: oauth]

  defp start(agents, config) do
    Enum.each(config.warnings, &Logger.warning("config.yaml: #{&1}"))

    _problems = Agents.reload(agents)

    :telemetry.execute([:wardrik_daemon, :started], %{}, %{wardrik: agents[:wardrik]})
  end
end
