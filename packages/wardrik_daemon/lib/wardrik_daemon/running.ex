defmodule WardrikDaemon.Running do
  @moduledoc """
  Runs the daemon once its store is up. `WardrikDaemon.Server` starts it.

  It reads `config.yaml` and `policies/`, then starts two groups:

    1. Extensions, each on its own: `WardrikBrave`, for `web_search`, `WardrikGateway`, which every
       model call goes through, `WardrikACP`, `WardrikDaemon.Rest`, which reads `rest`'s APIs,
       `WardrikComputer`, if `computers` names any, and `WardrikDaemon.EventWebhook`, if `events`
       is set. Agents look each up by name, so one that crashes restarts alone.
    2. Wardrik, with `WardrikDaemon.Authorizer`, and what restarts with it:
        * `WardrikDaemon.Pairings`.
        * `WardrikDaemon.Web.Endpoint`, the dashboard, unless `web.enabled` is `false`. Before it
          starts the `Phoenix.PubSub` that file uploads need.
        * `WardrikDaemon.CLIToken`, which writes `cli_token`. Making a new token revokes the last,
          so it comes before the port opens. A command sent on the last token would lose its
          stream.
        * `WardrikDaemon.HTTP`. Tool workers connected to it offer their tools to Wardrik. Nodes of
          a cluster share its port; see `WardrikDaemon.Cluster`.
        * A task that starts added MCP servers, defines the agents, and emits
          `[:wardrik_daemon, :started]`.

  A reload that finds `config.yaml` or `policies/` changed restarts it. If they don't read, it
  keeps running and logs why.
  """

  use Supervisor

  alias Wardrik.Principal
  alias WardrikDaemon.Agents
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Config
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.EventWebhook
  alias WardrikDaemon.Policies

  require Logger

  @doc "Starts it, with the options `WardrikDaemon.Server` passes."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts)

  @impl Supervisor
  def init(opts) do
    %{name: name, dirs: dirs, env: env, store: store, keys: keys, docs: docs} = Map.new(opts)

    read = fn -> read(dirs, env, build_sealed_vault(store, keys)) end
    {config, policies} = started = WardrikDaemon.ok!(read.())
    running = self()
    orgs = %{org: config.org, orgs: config.orgs, policies: policies}
    daemon = Wardrik.Store.scope(store, "wardrik_daemon")
    gateway = gateway(name)
    web = if config.web[:enabled], do: WardrikDaemon.Web.key(keys)
    events = event_webhooks(name, config.events)

    own = %{
      wardrik: name,
      store: daemon,
      orgs: orgs,
      config: config,
      dirs: dirs,
      env: env,
      web: web,
      docs: docs
    }

    agents = [
      wardrik: name,
      dir: Dirs.config(dirs, "agents"),
      config: config,
      restart: fn -> restart(running, read.(), started) end,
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
          store: store,
          vault_keys: keys,
          mcp: config.mcp,
          channels:
            WardrikDaemon.Direct.place(
              config.channels,
              %{wardrik: name, store: daemon},
              config.org
            ),
          notify: config.notify,
          sinks: events,
          defaults: config.defaults,
          prices: config.prices,
          model_options: config.model_options,
          endpoints: config.endpoints,
          middleware: [{WardrikGateway, gateway}],
          policies: Map.to_list(policies),
          resolver:
            {WardrikDaemon.Resolver,
             Map.merge(orgs, %{wardrik: name, config: config, store: daemon})},
          key_source: {WardrikDaemon.Keys, wardrik: name, deployment: config.deployment_keys},
          authorizer:
            {WardrikDaemon.Authorizer, %{access: config.access, store: daemon, orgs: orgs}},
          trusted_workers: config.trusted_workers,
          egress: WardrikDaemon.Egress.check(config),
          declarations: {Agents, agents}
        ] ++ config.wardrik ++ oauth(config, %{wardrik: name, config: config, store: daemon})
      )

    extensions =
      [
        {WardrikBrave,
         name: WardrikDaemon.Capabilities.brave(name),
         api_key: config.brave,
         key_help: WardrikDaemon.Capabilities.brave_help()},
        {WardrikGateway, [name: gateway] ++ config.gateway},
        {WardrikACP,
         name: WardrikDaemon.Harnesses.acp(name),
         worktrees: Dirs.data_home(dirs, "worktrees"),
         checkouts: config.checkouts,
         harnesses: config.harnesses},
        {WardrikDaemon.Rest,
         name: WardrikDaemon.Rest.name(name),
         apis: config.rest,
         dir: dirs.config,
         egress: WardrikDaemon.Egress.check(config)}
      ] ++ WardrikDaemon.Computers.children(name, config) ++ events

    http =
      [
        wardrik: name,
        authenticator: {WardrikDaemon.Authenticator, daemon},
        store: daemon,
        orgs: orgs,
        config: config,
        web: web,
        docs: docs,
        port: config.port,
        ip: config.ip
      ] ++ build_cluster_opts(config.cluster) ++ drain(opts[:shutdown_timeout])

    surfaces =
      [{WardrikDaemon.Pairings, name: WardrikDaemon.Pairings.name(name)}] ++
        dashboard(web, own) ++
        [
          {CLIToken,
           store: daemon, path: Dirs.data_home(dirs, "cli_token"), url: Config.url(config)},
          {WardrikDaemon.HTTP, http}
        ]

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

  defp supervisor(name, part, children, strategy) do
    options = [name: Module.concat(name, part), strategy: strategy]
    %{id: part, type: :supervisor, start: {Supervisor, :start_link, [children, options]}}
  end

  defp gateway(name), do: Module.concat(name, Gateway)

  defp event_webhooks(_name, nil), do: []

  defp event_webhooks(name, opts) do
    webhook = Module.concat(name, EventWebhook)
    [{EventWebhook, [name: webhook] ++ opts}]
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

  defp read(dirs, env, vault) do
    path = Dirs.config(dirs, "policies")

    with {:ok, config} <- Config.read(dirs, env, vault),
         {:ok, policies} <- Policies.read(path),
         do: {:ok, {config, policies}}
  end

  defp restart(_running, {:ok, same}, same), do: false

  defp restart(running, {:ok, _changed}, _started) do
    Logger.info("Wardrik restarts to read config.yaml and policies/ as they are now.")
    # It stops the tree that would supervise it.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    _stopper = spawn(fn -> Supervisor.stop(running, :shutdown) end)
    true
  end

  defp restart(_running, {:error, why}, _started) do
    Logger.warning("Wardrik kept config.yaml and policies/ as they read at start. #{why}")
    false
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
