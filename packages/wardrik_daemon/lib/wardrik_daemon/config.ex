defmodule WardrikDaemon.Config do
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Cluster
  alias WardrikDaemon.Config.Access
  alias WardrikDaemon.Config.Channels
  alias WardrikDaemon.Config.Computers
  alias WardrikDaemon.Config.Harnesses
  alias WardrikDaemon.Config.MCP
  alias WardrikDaemon.Config.Media
  alias WardrikDaemon.Config.Notify
  alias WardrikDaemon.Config.OAuth
  alias WardrikDaemon.Config.Options
  alias WardrikDaemon.Config.Orgs
  alias WardrikDaemon.Config.Rest
  alias WardrikDaemon.Config.Runners
  alias WardrikDaemon.Config.Services
  alias WardrikDaemon.Config.Sources
  alias WardrikDaemon.Config.Workers
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.EventWebhook
  alias WardrikDaemon.SavedConfig

  @wardrik [
    :deployment,
    :idle_timeout,
    :approval_timeout,
    :timezone,
    :retention,
    :triggers,
    :agents,
    :broker
  ]

  # The release's own name, which a deployment replaces with its own.
  # credo:disable-for-next-line Wardrik.Credo.Check.NoProductNameInText
  @name "Wardrik"

  @schema [
            name: [
              type: :string,
              default: @name,
              doc:
                "The name that people see for the deployment: the title of its MCP server, the " <>
                  "name of each OAuth client that it registers unless `oauth.client_name` is " <>
                  "set, and the title of its sign-in page."
            ],
            org: [type: :string, default: "default", doc: "The deployment's org."],
            orgs: [
              type: {:map, :string, :any},
              default: %{},
              doc: "Other orgs to run agents for. See `WardrikDaemon.Config.Orgs`."
            ],
            roles: [
              type: {:map, :string, :any},
              default: %{},
              doc: "What each role may do. See `WardrikDaemon.Config.Access`."
            ],
            bindings: [
              type: {:list, :any},
              default: [],
              doc: "Who holds each role, in which org. See `WardrikDaemon.Config.Access`."
            ],
            deployment_keys: [
              type: :boolean,
              default: true,
              doc:
                "`true` to let agents use the API keys sealed as the deployment's where their " <>
                  "owners hold none. See `WardrikDaemon.Keys`."
            ],
            allow_private_urls: [
              type: :boolean,
              default: false,
              doc:
                "`true` to let orgs and people add MCP servers, webhooks and OAuth apps at " <>
                  "loopback, private and link-local addresses. For local use only. See " <>
                  "`WardrikDaemon.Egress`."
            ],
            base_url: [
              type: :string,
              doc:
                "Where people and services reach the deployment. The HTTP API's URL unless set."
            ],
            defaults: [
              type: {:map, :string, :any},
              default: %{},
              doc: "What every agent's file gets where it says nothing."
            ],
            models: [
              type: :keyword_list,
              default: [],
              doc: "How agents call models.",
              keys: [
                prices: [
                  type: {:map, :string, :any},
                  default: %{},
                  doc: """
                  Prices for models the catalog lacks, by model spec, in dollars per million
                  tokens: `input`, `output`, `cache_read` and `cache_write`, or `priced_as` another
                  model, each with an optional `markup`. See `Wardrik.Setup.price/2`.
                  """
                ],
                options: [
                  type: {:map, :string, :any},
                  default: %{},
                  doc: """
                  Options that `ReqLLM` takes for every model call, such as `temperature` or
                  `base_url`. An agent's `model_options` merge over them. See
                  `Wardrik`'s `:model_options`.
                  """
                ],
                endpoints: [
                  type: {:map, :string, :any},
                  default: %{},
                  doc: """
                  Models by name, each called at its own `base_url`, such as a local
                  OpenAI-compatible server: `model`, a model spec, `base_url`, and optionally
                  `key`, the name of the API key it's called with. An agent whose `model` names
                  one calls it there. See `Wardrik`'s `:endpoints`.
                  """
                ],
                gateway: [
                  type: {:map, :string, :any},
                  default: %{},
                  doc: """
                  What every model call goes through: `fallbacks`, `max_concurrency`, the most
                  concurrent calls by model, `max_per_provider`, the most concurrent calls to any
                  one provider, which is 64 unless set, `limits` by provider (`requests_per_minute`,
                  `tokens_per_minute`), `breaker` (`failures`, and `within` and `open_for` in
                  seconds), and `wait`, the longest a call waits, in seconds. See
                  `WardrikGateway`.
                  """
                ]
              ]
            ],
            mcp: [
              type: {:map, :string, :any},
              default: %{},
              doc: "MCP servers agents may call. See `WardrikDaemon.Config.MCP`."
            ],
            harnesses: [
              type: {:map, :string, :any},
              default: %{},
              doc: "Coding agents agents may call. See `WardrikDaemon.Config.Harnesses`."
            ],
            workers: [
              type: {:map, :string, :any},
              default: %{},
              doc: "Tool workers that an app serves at a URL. See `WardrikDaemon.Config.Workers`."
            ],
            http_hosts: [
              type: {:list, :string},
              default: [],
              doc: """
              Hosts that a worker's URL may reach over plain `http`, beyond private addresses and
              cluster services, such as `[tools.internal, "*.corp.example"]`. See
              `Wardrik.HTTPHosts`.
              """
            ],
            rest: [
              type: {:map, :string, :any},
              default: %{},
              doc:
                "HTTP APIs agents may call, from their descriptions. See `WardrikDaemon.Config.Rest`."
            ],
            checkouts: [
              type: {:map, :string, :any},
              default: %{},
              doc:
                "Git repositories coding agents work in, by name. See `WardrikDaemon.Config.Harnesses`."
            ],
            computers: [
              type: {:map, :string, :any},
              default: %{},
              doc: "Computers agents work in. See `WardrikDaemon.Config.Computers`."
            ],
            runners: [
              type: {:map, :string, :any},
              default: %{},
              doc:
                "Where the `run:` steps of workflow jobs run, by name. See `WardrikDaemon.Config.Runners`."
            ],
            media: [
              type: {:map, :string, :any},
              doc:
                "Where the images and videos agents share from their computers are kept. See `WardrikDaemon.Config.Media`."
            ],
            services: [
              type: :keyword_list,
              default: [],
              doc:
                "HTTP services that answer tools for every agent, by the name of the tool. See `WardrikDaemon.Config.Services`.",
              keys: [
                web_search: [
                  type: {:map, :string, :any},
                  doc: "Answers `web_search`. See `WardrikDaemon.SearchService`."
                ]
              ]
            ],
            sprites: [
              type: :keyword_list,
              default: [],
              doc: "Sprites, which computers run on. See `WardrikComputer.Sprites`.",
              keys: [
                token: [
                  type: :string,
                  doc:
                    "A Sprites access token. The deployment's secret `SPRITES_TOKEN`, sealed for " <>
                      "`api_key`, unless set."
                ],
                base_url: [
                  type: :string,
                  doc: "Where the Sprites API is. `https://api.sprites.dev` unless set."
                ],
                registries: [
                  type: {:map, :string, :string},
                  doc:
                    "The private registries that computers' images come from. Each entry maps a " <>
                      "registry's host to the name of the deployment's secret that holds its " <>
                      "login, `USER:TOKEN`, sealed for `api_key`, such as " <>
                      "`{ghcr.io: GHCR_LOGIN}`. Docker Hub's host is `docker.io`."
                ],
                prefix: [
                  type: :string,
                  default: "wardrik",
                  doc:
                    "What its Sprites' names start with. A Sprite with this prefix is deleted " <>
                      "once it's unused for a week, so deployments that share a Fly " <>
                      "organization each need their own."
                ]
              ]
            ],
            kubernetes: [
              type: :keyword_list,
              doc:
                "A Kubernetes cluster, which computers run on in place of Sprites, one pod for " <>
                  "each. See `WardrikComputer.Kubernetes`.",
              keys: [
                kubeconfig: [
                  type: :string,
                  doc:
                    "The path of a kubeconfig file. Without it, computers run in the cluster " <>
                      "that the daemon runs in, with its pod's service account."
                ],
                context: [
                  type: :string,
                  doc: "The kubeconfig's context. Its current context unless set."
                ],
                namespace: [
                  type: :string,
                  default: "default",
                  doc: "The namespace that computers' pods run in."
                ],
                pull_secrets: [
                  type: {:list, :string},
                  doc:
                    "The names of Secrets in the namespace, of type " <>
                      "`kubernetes.io/dockerconfigjson`, that log in to private registries."
                ],
                prefix: [
                  type: :string,
                  default: "wardrik",
                  doc:
                    "What its pods' names start with. A pod in the namespace with this prefix " <>
                      "is deleted once it's unused for a week, so deployments that share a " <>
                      "namespace each need their own."
                ]
              ]
            ],
            oauth: [
              type: {:map, :string, :any},
              doc:
                "Services people sign in to. Sign-ins are on whenever `base_url` is set, even " <>
                  "without this section. See `WardrikDaemon.Config.OAuth`."
            ],
            channels: [
              type: {:map, :string, :any},
              default: %{},
              doc: "Chat apps agents are reached through. See `WardrikDaemon.Config.Channels`."
            ],
            notify: [
              type: {:map, :string, :any},
              default: %{},
              doc: "Where agents' notices go. See `WardrikDaemon.Config.Notify`."
            ],
            events: [
              type: :keyword_list,
              doc:
                "Where agents' events and the audit's changes go. See `WardrikDaemon.EventWebhook`.",
              keys: Options.public(EventWebhook.schema(), [:vault])
            ],
            workspace: [
              type: {:map, :string, :any},
              doc: """
              `shared`: agents' workspaces other agents may mount, keyed by the sharing agent's
              `agent:NAME`. Each has `read` and `write` lists of the agents that mount it, each
              written `agent:NAME`. Each name is an agent's in the mounting agent's own org.
              """
            ],
            brave: [
              type: :keyword_list,
              doc: "Brave Search, for `web_search`.",
              keys: [
                api_key: [type: :string, required: true, doc: "The key it searches with."]
              ]
            ],
            vault: [
              type: :keyword_list,
              default: [],
              doc: "The vault.",
              keys: [keys: [type: {:list, :string}, default: [], doc: "The vault's keys."]]
            ],
            http: [
              type: :keyword_list,
              default: [],
              doc: "The HTTP API.",
              keys: [
                port: [
                  type: {:custom, __MODULE__, :port, []},
                  default: 4747,
                  doc: "The port it listens on."
                ],
                ip: [
                  type: {:custom, __MODULE__, :ip, []},
                  default: "127.0.0.1",
                  doc: "The address it listens on. `WARDRIK_HTTP_IP` unless set."
                ],
                trusted_workers: [
                  type: :boolean,
                  default: true,
                  doc: """
                  `false` to label every answer of a tool worker as content from outside. If
                  `true`, only the answers of tools that declare open world, and answers that a
                  worker labels itself, are labelled.
                  """
                ]
              ]
            ],
            web: [
              type: :keyword_list,
              default: [],
              doc: "The web dashboard, at `/web` on the HTTP API's port.",
              keys: [
                enabled: [
                  type: :boolean,
                  default: true,
                  doc: "`false` to turn the dashboard off. Sign in with `wardrik web`."
                ],
                session_days: [
                  type: :pos_integer,
                  default: 30,
                  doc:
                    "How long a sign-in lasts. Each page that loads with less than half of it " <>
                      "left starts it over."
                ]
              ]
            ],
            cluster: [
              type: :keyword_list,
              doc: "Other daemons this one runs as one with. See `WardrikDaemon.Cluster`.",
              keys: [
                nodes: [
                  type: {:list, :string},
                  doc: "Every node, this one among them: `a` on this machine, or `wardrik@HOST`."
                ],
                dns: [
                  type: :string,
                  doc: "A name that resolves to an address for each node, in place of `nodes`."
                ],
                size: [type: :pos_integer, doc: "How many nodes there are, with `dns`."]
              ]
            ],
            storage: [
              type: :keyword_list,
              doc: "Where everything is kept: `postgres` or `s3`. The node's disk unless set.",
              keys: [
                postgres: [
                  type: :keyword_list,
                  doc: "Keeps everything in Postgres.",
                  keys: [
                    url: [
                      type: {:custom, __MODULE__, :postgres, []},
                      required: true,
                      doc: "A `postgres://` URL."
                    ]
                  ]
                ],
                s3: [
                  type: :keyword_list,
                  doc: "Keeps everything in an S3 bucket: AWS, R2, Tigris or MinIO.",
                  keys: [
                    bucket: [type: :string, required: true, doc: "The bucket."],
                    endpoint: [
                      type: :string,
                      required: true,
                      doc: "The service's URL, such as `https://s3.us-east-1.amazonaws.com`."
                    ],
                    region: [
                      type: :string,
                      doc: "As the service names it. `us-east-1` unless set; R2 takes `auto`."
                    ],
                    access_key_id: [type: :string, required: true, doc: "The key's ID."],
                    secret_access_key: [type: :string, required: true, doc: "The key's secret."],
                    session_token: [type: :string, doc: "For temporary credentials."],
                    prefix: [
                      type: :string,
                      doc: "Where in the bucket keys go. `wardrik` unless set."
                    ],
                    headers: [
                      type: {:map, :string, :string},
                      doc: "Sent with every request, such as `x-tigris-consistent: \"true\"`."
                    ]
                  ]
                ]
              ]
            ]
          ] ++ Keyword.take(Wardrik.schema().schema, @wardrik)

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Reads `config.yaml`.

      org: acme
      base_url: https://agents.acme.example
      defaults:
        model: anthropic:claude-haiku-4-5
      http:
        port: 4747

  ## Keys

  #{NimbleOptions.docs(@schema)}

  #{Enum.map_join(@wardrik, ", ", &"`#{&1}`")} are `Wardrik.start_link/1`'s options.

    * `tools`, `tokens` and `ssh` are skipped with a warning. Any other unknown key is
      an error that names its path.
    * YAML writes atoms as strings (`flow: device`) and keyword lists as maps.
    * `${NAME}` reads the environment, the env file, then the deployment's vault secret `NAME`.
      `vault`, `http`, `storage` and `cluster` read the environment only.
  """

  @bootstrap ~w(vault http storage cluster)
  @later ~w(tools tokens ssh)

  # The struct holds one field for each top-level key of config.yaml.
  # credo:disable-for-next-line Credo.Check.Warning.StructFieldAmount
  defstruct name: @name,
            org: "default",
            orgs: %{},
            access: nil,
            base_url: nil,
            deployment_keys: true,
            allow_private_urls: false,
            defaults: %{},
            prices: %{},
            model_options: [],
            endpoints: %{},
            gateway: [],
            mcp: [],
            harnesses: [],
            workers: [],
            http_hosts: [],
            rest: [],
            checkouts: [],
            computers: Computers.none(),
            oauth: nil,
            channels: [],
            notify: [],
            events: nil,
            workspace: [],
            brave: nil,
            services: %{},
            keys: [],
            http: [port: 4747, ip: {127, 0, 0, 1}, trusted_workers: true],
            web: [enabled: true, session_days: 30],
            storage: nil,
            cluster: nil,
            wardrik: [],
            warnings: []

  @typedoc "Where everything is kept: Postgres's URL, an S3 bucket's `Wardrik.Store.S3` options, or `nil` for the node's disk."
  @type storage() :: {:postgres, String.t()} | {:s3, keyword()} | nil

  @type t() :: %__MODULE__{
          name: String.t(),
          org: String.t(),
          orgs: %{String.t() => Orgs.entry()},
          access: Access.t(),
          base_url: String.t() | nil,
          deployment_keys: boolean(),
          allow_private_urls: boolean(),
          defaults: map(),
          prices: %{String.t() => keyword()},
          model_options: keyword(),
          endpoints: %{String.t() => WardrikCore.endpoint()},
          gateway: keyword(),
          mcp: keyword(),
          harnesses: [{String.t(), keyword()}],
          workers: [{String.t(), Workers.entry()}],
          http_hosts: [String.t()],
          rest: [{String.t(), Rest.t()}],
          checkouts: [{String.t(), keyword()}],
          computers: Computers.t(),
          oauth: keyword() | nil,
          channels: keyword(),
          notify: keyword(),
          events: keyword() | nil,
          workspace: [shared: %{String.t() => %{read: [String.t()], write: [String.t()]}}],
          brave: String.t() | nil,
          services: %{atom() => Services.t()},
          keys: [String.t()],
          http: [port: :inet.port_number(), ip: :inet.ip_address(), trusted_workers: boolean()],
          web: [enabled: boolean(), session_days: pos_integer()],
          storage: storage(),
          cluster: Cluster.t() | nil,
          wardrik: keyword(),
          warnings: [String.t()]
        }

  @typedoc "Looks up the deployment's secret `name` in the vault. Returns `:error` if it isn't there."
  @type vault() :: (String.t() -> {:ok, String.t()} | :error)

  @doc """
  Reads `config.yaml` from the config directory, filling `${NAME}` from `env`, then `vault`.

  A missing file reads as the defaults. `saved` fills in the settings that the file leaves out. See
  `WardrikDaemon.SavedConfig`.
  """
  @spec read(Dirs.t(), %{String.t() => String.t()}, vault() | nil, SavedConfig.settings()) ::
          {:ok, t()} | {:error, String.t()}
  def read(dirs, env, vault \\ nil, saved \\ %{}) do
    path = Dirs.config(dirs, "config.yaml")

    with {:ok, yaml} <- yaml(path, env),
         {:ok, early} <- interpolate(Map.take(yaml, @bootstrap), env, nil),
         {:ok, late} <- interpolate(Map.drop(yaml, @bootstrap ++ @later), env, vault),
         {:ok, opts} <-
           early
           |> Map.merge(late)
           |> SavedConfig.fill(saved)
           |> Options.validate(@schema, nil),
         {:ok, config} <- sections(opts) do
      {:ok, %{config | warnings: later(yaml)}}
    else
      {:error, why} -> {:error, "#{path}: #{why}"}
    end
  end

  @doc "Reads what's needed before the vault opens: the vault's keys, where HTTP listens, `storage` and `cluster`. Fills in `${NAME}` from `env` alone."
  @spec bootstrap(Dirs.t(), %{String.t() => String.t()}) ::
          {:ok,
           %{
             keys: [String.t()],
             port: :inet.port_number(),
             ip: :inet.ip_address(),
             storage: storage(),
             cluster: Cluster.t() | nil
           }}
          | {:error, String.t()}
  def bootstrap(dirs, env) do
    path = Dirs.config(dirs, "config.yaml")

    with {:ok, yaml} <- yaml(path, env),
         {:ok, early} <- interpolate(Map.take(yaml, @bootstrap), env, nil),
         {:ok, opts} <- validate(yaml, early),
         {:ok, cluster} <- Cluster.new(opts[:cluster]),
         {:ok, storage} <- storage(opts[:storage]) do
      {:ok,
       %{
         keys: opts[:vault][:keys],
         port: opts[:http][:port],
         ip: opts[:http][:ip],
         storage: storage,
         cluster: cluster
       }}
    else
      {:error, why} -> {:error, "#{path}: #{why}"}
    end
  end

  @doc "Returns the `${NAME}`s `config.yaml` names outside `vault`, `http`, `storage` and `cluster`. The vault may hold these."
  @spec sealable(Dirs.t()) :: [String.t()]
  def sealable(dirs) do
    dirs
    |> list_sealable_uses()
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
  end

  @doc """
  Returns each `${NAME}` the vault may hold, the same names that `sealable/1` returns, with the key
  that names it.

      [{"GITHUB_TOKEN", "mcp.github.headers.Authorization"}]
  """
  @spec list_sealable_uses(Dirs.t()) :: [{String.t(), String.t()}]
  def list_sealable_uses(dirs) do
    case read_yaml(dirs) do
      {:ok, yaml} ->
        yaml
        |> Map.drop(@bootstrap ++ @later)
        |> find_uses([])

      {:error, _why} ->
        []
    end
  end

  @doc "Reads `config.yaml` as it's written, without filling in `${NAME}`. A missing file has no keys."
  @spec read_yaml(Dirs.t()) :: {:ok, map()} | {:error, String.t()}
  def read_yaml(dirs) do
    dirs
    |> Dirs.config("config.yaml")
    |> yaml()
  end

  defp find_uses(text, path) when is_binary(text) do
    key =
      path
      |> Enum.reverse()
      |> Enum.join(".")

    text
    |> names()
    |> Enum.map(&{&1, key})
  end

  defp find_uses(map, path) when is_map(map),
    do: Enum.flat_map(map, fn {key, value} -> find_uses(value, [to_string(key) | path]) end)

  defp find_uses(list, path) when is_list(list), do: Enum.flat_map(list, &find_uses(&1, path))
  defp find_uses(_other, _path), do: []

  @doc """
  Returns the HTTP API's URL. An API that listens on every address is reached on the loopback
  address: `127.0.0.1` for `0.0.0.0`, and `::1` for `::`.

      "http://127.0.0.1:4747"
      "http://[::1]:4747"
  """
  @spec url(t()) :: String.t()
  def url(%__MODULE__{http: http}) do
    port = http[:port]

    host =
      http[:ip]
      |> choose_loopback()
      |> :inet.ntoa()
      |> to_string()

    URI.to_string(%URI{scheme: "http", host: host, port: port})
  end

  defp choose_loopback({0, 0, 0, 0}), do: {127, 0, 0, 1}
  defp choose_loopback({0, 0, 0, 0, 0, 0, 0, 0}), do: {0, 0, 0, 0, 0, 0, 0, 1}
  defp choose_loopback(ip), do: ip

  @doc """
  Returns the URL of the dashboard's chat page, which chat channels link conversations to, or `nil`
  when the dashboard is off.
  """
  @spec chat_url(t()) :: String.t() | nil
  def chat_url(%__MODULE__{web: web} = config) do
    if web[:enabled], do: base_url(config) <> "/web/chat"
  end

  @doc "Returns where people and services reach the deployment: `base_url`, or `url/1` if it isn't set."
  @spec base_url(t()) :: String.t()
  def base_url(%__MODULE__{base_url: nil} = config), do: url(config)
  def base_url(%__MODULE__{base_url: base_url}), do: String.trim_trailing(base_url, "/")

  @doc false
  @spec port(term()) :: {:ok, 0..65_535} | {:error, String.t()}
  def port(port) when is_integer(port) and port in 0..65_535, do: {:ok, port}
  def port(_port), do: {:error, "is a port number"}

  @doc false
  @spec ip(term()) :: {:ok, :inet.ip_address()} | {:error, String.t()}
  def ip(text) when is_binary(text) do
    charlist = to_charlist(text)

    case :inet.parse_address(charlist) do
      {:ok, ip} -> {:ok, ip}
      {:error, _reason} -> ip(nil)
    end
  end

  def ip(_ip), do: {:error, "is an address, such as 127.0.0.1"}

  @doc false
  @spec postgres(term()) :: {:ok, String.t()} | {:error, String.t()}
  def postgres("postgres" <> _rest = url), do: {:ok, url}
  def postgres(_url), do: {:error, "is a postgres:// URL"}

  defp yaml(path, %{"WARDRIK_HTTP_IP" => ip}) do
    with {:ok, yaml} <- yaml(path) do
      case Map.get(yaml, "http", %{}) do
        http when is_map(http) -> {:ok, Map.put(yaml, "http", Map.put_new(http, "ip", ip))}
        _other -> {:ok, yaml}
      end
    end
  end

  defp yaml(path, _env), do: yaml(path)

  defp yaml(path) do
    case YamlElixir.read_from_file(path) do
      {:ok, yaml} when is_map(yaml) -> {:ok, yaml}
      {:ok, nil} -> {:ok, %{}}
      {:ok, _other} -> {:error, "is a set of keys"}
      {:error, %YamlElixir.FileNotFoundError{}} -> {:ok, %{}}
      {:error, error} -> {:error, "isn't YAML: #{Exception.message(error)}"}
    end
  end

  defp later(yaml),
    do:
      for(
        key <- @later,
        Map.has_key?(yaml, key),
        do: "#{key} isn't supported here yet, so it's passed over"
      )

  defp sections(opts) do
    org = opts[:org]

    with {:ok, mcp} <- MCP.read(opts[:mcp]),
         {:ok, harnesses} <- Harnesses.read(opts[:harnesses]),
         {:ok, workers} <- Workers.read(opts[:workers], org, opts[:http_hosts]),
         {:ok, rest} <- Rest.read(opts[:rest]),
         {:ok, checkouts} <- Harnesses.checkouts(opts[:checkouts]),
         {:ok, media} <- Media.read(opts[:media]),
         {:ok, services} <- Services.read(opts[:services]),
         adapter = Computers.adapter(opts[:sprites], opts[:kubernetes]),
         {:ok, computers} <- Computers.read(opts[:computers], adapter, media),
         {:ok, runners} <- Runners.read(opts[:runners], Computers.names(computers)),
         computers = %{computers | runners: runners},
         {:ok, channels} <- Channels.read(opts[:channels], org),
         {:ok, notify} <- Notify.read(opts[:notify], Enum.map(channels, &elem(&1, 0))),
         {:ok, orgs} <-
           Orgs.read(
             opts[:orgs],
             define(
               mcp: mcp,
               harnesses: harnesses,
               rest: rest,
               computers: computers.templates,
               channels: channels,
               notify: notify[:targets]
             )
           ),
         {:ok, access} <- Access.read(opts[:roles], opts[:bindings], declare(orgs, org), org),
         {:ok, channels} <- check_owned_channels(channels, orgs, org),
         {:ok, workspace} <- workspace(opts[:workspace]),
         {:ok, prices} <- prices(opts[:models][:prices]),
         {:ok, model_options} <- model_options(opts[:models][:options]),
         {:ok, endpoints} <- endpoints(opts[:models][:endpoints]),
         {:ok, gateway} <- gateway(opts[:models][:gateway], Map.keys(endpoints)),
         {:ok, cluster} <- Cluster.new(opts[:cluster]),
         {:ok, storage} <- storage(opts[:storage]) do
      config = %__MODULE__{
        name: opts[:name],
        org: org,
        orgs: orgs,
        access: access,
        base_url: opts[:base_url],
        deployment_keys: opts[:deployment_keys],
        allow_private_urls: opts[:allow_private_urls],
        defaults: opts[:defaults],
        prices: prices,
        model_options: model_options,
        endpoints: endpoints,
        gateway: gateway,
        mcp: mcp,
        harnesses: harnesses,
        workers: workers,
        http_hosts: opts[:http_hosts],
        rest: rest,
        checkouts: checkouts,
        computers: computers,
        channels: channels,
        notify: notify,
        events: opts[:events],
        workspace: workspace,
        brave: opts[:brave][:api_key],
        services: services,
        keys: opts[:vault][:keys],
        http: Keyword.take(opts[:http], [:port, :ip, :trusted_workers]),
        web: opts[:web],
        storage: storage,
        cluster: cluster,
        wardrik: Keyword.take(opts, @wardrik)
      }

      with {:ok, oauth} <- read_oauth(opts[:oauth], config),
           do: {:ok, refer_credentials(%{config | oauth: oauth})}
    end
  end

  defp read_oauth(section, config) do
    page = base_url(config) <> "/oauth"

    oauth =
      section
      |> choose_oauth(config)
      |> OAuth.read(page)

    with {:ok, oauth} <- oauth, do: {:ok, name_client(oauth, config.name)}
  end

  defp name_client(nil, _name), do: nil
  defp name_client(oauth, name), do: Keyword.put_new(oauth, :client_name, name)

  defp choose_oauth(nil, %__MODULE__{base_url: nil}), do: nil
  defp choose_oauth(nil, %__MODULE__{}), do: %{}
  defp choose_oauth(section, %__MODULE__{}), do: section

  # Wardrik signs in with the app a reference names, so a credential written as one of oauth's
  # providers becomes the deployment's app of that name. Other credentials are secrets or a
  # broker's, by their own names.
  defp refer_credentials(%__MODULE__{} = config) do
    references = list_references(config)

    %{
      config
      | mcp: Enum.map(config.mcp, &refer_server(&1, references)),
        rest: Enum.map(config.rest, &refer_api(&1, references)),
        computers: Computers.refer(config.computers, references)
    }
  end

  @doc "Returns the reference of each OAuth app that `config.yaml`'s `oauth` names, by its name."
  @spec list_references(t()) :: %{String.t() => String.t()}
  def list_references(%__MODULE__{oauth: oauth}) do
    providers = oauth[:providers] || []

    Map.new(providers, fn {name, _opts} ->
      {name, Wardrik.OAuth.Apps.reference(%{owner: Wardrik.Owned.deployment(), name: name})}
    end)
  end

  defp refer_server({name, opts}, references) do
    {name, Keyword.replace_lazy(opts, :credential_name, &Map.get(references, &1, &1))}
  end

  defp refer_api({name, %Rest{options: opts} = api}, references) do
    opts =
      Enum.reduce([:auth, :headers], opts, fn key, opts ->
        Keyword.replace_lazy(opts, key, &Sources.refer(&1, references))
      end)

    {name, %{api | options: opts}}
  end

  defp declare(orgs, org), do: [org | Map.keys(orgs) -- ["*"]]

  defp storage(nil), do: {:ok, nil}
  defp storage(postgres: [url: url]), do: {:ok, {:postgres, url}}

  defp storage(s3: s3) do
    {headers, s3} = Keyword.pop(s3, :headers, %{})
    {:ok, {:s3, s3 ++ [headers: Map.to_list(headers)]}}
  end

  defp storage(_both_or_neither), do: {:error, "storage: give one of postgres and s3"}

  defp define(sections) do
    Map.new(sections, fn {kind, entries} ->
      {Atom.to_string(kind), Enum.map(entries, &to_string(elem(&1, 0)))}
    end)
  end

  defp check_owned_channels(channels, orgs, org) do
    Options.each(channels, fn name, {adapter, opts} ->
      with {:ok, owner} <- owner(orgs, name, org),
           do: {:ok, {adapter, Keyword.replace!(opts, :owner, owner)}}
    end)
  end

  defp owner(orgs, name, org) do
    case Orgs.using(orgs, kind: :channels, name: to_string(name), org: org) do
      :all ->
        {:ok, "*"}

      [owner] ->
        {:ok, owner}

      several ->
        {:error,
         "channels.#{name}: is listed by #{Enum.join(several, " and ")}; a channel serves one org, or every org under \"*\""}
    end
  end

  defp prices(models) do
    Options.load_modules([Wardrik.Setup])
    with {:ok, prices} <- Options.each(models, &price/2), do: {:ok, Map.new(prices)}
  end

  defp price(spec, price) when is_map(price) do
    path = "models.prices.#{spec}"

    with {:ok, price} <- Options.convert(price, [], path),
         {:ok, _priced} <- Options.call_builder(fn -> Wardrik.Setup.price(spec, price) end, path),
         do: {:ok, price}
  end

  defp price(spec, _price),
    do:
      {:error,
       "models.prices.#{spec}: holds input and output, dollars per million tokens, or priced_as, and markup"}

  @endpoint [
    model: [type: :string, required: true],
    base_url: [type: :string, required: true],
    key: [type: :string]
  ]

  defp endpoints(yaml) do
    with {:ok, endpoints} <- Options.each(yaml, &endpoint/2), do: {:ok, Map.new(endpoints)}
  end

  defp endpoint(name, yaml) do
    path = "models.endpoints.#{name}"

    with {:ok, endpoint} <- Options.validate(yaml, @endpoint, path),
         :ok <- parse_model(endpoint[:model], path),
         do: {:ok, endpoint}
  end

  defp parse_model(spec, path) do
    case ReqLLM.model(spec) do
      {:ok, _model} -> :ok
      {:error, _reason} -> {:error, Options.at(path, "#{spec} isn't a model")}
    end
  end

  # Checked against ReqLLM's own options, without their defaults: each call fills those in.
  defp model_options(yaml) do
    schema = ReqLLM.Provider.Options.generation_schema().schema

    with {:ok, options} <- Options.convert(yaml, schema, "models.options"),
         {:ok, _checked} <- Options.validate_schema(options, schema, "models.options"),
         do: {:ok, options}
  end

  @gateway "models.gateway"
  @breaker [failures: [], within: [], open_for: []]
  @limit [requests_per_minute: [], tokens_per_minute: []]

  # YAML gives seconds and maps; the gateway takes milliseconds and keyword lists.
  defp gateway(yaml, endpoints) do
    schema = WardrikGateway.schema(endpoints).schema
    settings = Keyword.delete(schema, :endpoints)

    with {:ok, opts} <-
           yaml
           |> Map.drop(["limits", "breaker"])
           |> Options.convert(settings, @gateway),
         {:ok, limits} <-
           yaml
           |> Map.get("limits", %{})
           |> Options.each(&limit/2),
         {:ok, breaker} <-
           yaml
           |> Map.get("breaker", %{})
           |> Options.convert(@breaker, "#{@gateway}.breaker") do
      opts =
        opts
        |> Keyword.update(:wait, nil, &milliseconds/1)
        |> Keyword.put(:endpoints, endpoints)
        |> Keyword.put(:limits, Map.new(limits))
        |> Keyword.put(:breaker, Enum.map(breaker, &breaker_setting/1))
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)

      with {:ok, _checked} <- Options.validate_schema(opts, schema, @gateway), do: {:ok, opts}
    end
  end

  defp limit(provider, limit),
    do: Options.convert(limit, @limit, "#{@gateway}.limits.#{provider}")

  defp breaker_setting({:failures, failures}), do: {:failures, failures}
  defp breaker_setting({key, seconds}), do: {key, milliseconds(seconds)}

  defp milliseconds(seconds) when is_number(seconds), do: round(seconds * 1000)
  defp milliseconds(other), do: other

  defp workspace(nil), do: {:ok, []}

  defp workspace(%{"shared" => shared} = workspace)
       when is_map(shared) and map_size(workspace) == 1 do
    case Enum.find(shared, fn {agent, rule} -> not (agent?(agent) and rule?(rule)) end) do
      nil ->
        {:ok,
         [
           shared:
             Map.new(shared, fn {agent, rule} ->
               {name(agent), %{read: mounting(rule, "read"), write: mounting(rule, "write")}}
             end)
         ]}

      {agent, _rule} ->
        {:error,
         "workspace.shared.#{agent}: the key is agent:NAME, and the value holds read and write, each a list of agent:NAME"}
    end
  end

  defp workspace(_workspace),
    do: {:error, "workspace: holds shared, the agents' workspaces other agents may mount"}

  defp rule?(rule) when is_map(rule),
    do:
      Enum.all?(rule, fn {key, agents} ->
        key in ["read", "write"] and is_list(agents) and Enum.all?(agents, &agent?/1)
      end)

  defp rule?(_rule), do: false

  # An agent as agent:NAME exactly: no patterns.
  defp agent?(agent), do: match?({:ok, _name}, AgentRecords.subject(agent))

  defp name(agent) do
    {:ok, name} = AgentRecords.subject(agent)
    name
  end

  defp mounting(rule, mode) do
    rule
    |> Map.get(mode, [])
    |> Enum.map(&name/1)
  end

  defp validate(yaml, early) do
    settings =
      yaml
      |> Map.drop(@later)
      |> Map.merge(early)

    Options.validate(settings, @schema, nil)
  end

  defp interpolate(term, env, vault) do
    values =
      term
      |> names()
      |> Enum.uniq()
      |> Map.new(&{&1, value(&1, env, vault)})

    case for {name, :error} <- values, do: name do
      [] -> {:ok, replace(term, values)}
      [name | _rest] -> {:error, "names ${#{name}}, which #{unset(vault)}"}
    end
  end

  defp value(name, env, vault) do
    case {Map.fetch(env, name), vault} do
      {{:ok, value}, _vault} -> {:ok, value}
      {:error, nil} -> :error
      {:error, vault} -> vault.(name)
    end
  end

  defp unset(nil), do: "neither the environment nor the env file sets"
  defp unset(_vault), do: "neither the environment, the env file nor the vault holds"

  defp names(text) when is_binary(text),
    do: for([_whole, name] <- Regex.scan(~r/\$\{(\w+)\}/, text), do: name)

  defp names(map) when is_map(map), do: Enum.flat_map(map, fn {_key, value} -> names(value) end)
  defp names(list) when is_list(list), do: Enum.flat_map(list, &names/1)
  defp names(_other), do: []

  defp replace(text, values) when is_binary(text) do
    Regex.replace(~r/\$\{(\w+)\}/, text, fn _whole, name ->
      {:ok, value} = Map.fetch!(values, name)
      value
    end)
  end

  defp replace(map, values) when is_map(map),
    do: Map.new(map, fn {key, value} -> {key, replace(value, values)} end)

  defp replace(list, values) when is_list(list), do: Enum.map(list, &replace(&1, values))
  defp replace(other, _values), do: other
end
