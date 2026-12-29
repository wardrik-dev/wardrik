defmodule Wardrik do
  @moduledoc """
  Runs your app's agents, holds them to policies, and records what they do.

  To run an agent for the first time, follow [Your first agent](getting-started.md). This page
  describes the module that your app runs agents with:

      defmodule MyApp.AgentRuntime do
        use Wardrik, otp_app: :my_app
      end

      # In your application's supervision tree
      children = [MyApp.AgentRuntime]

  With the runtime started, define an agent once, and then talk to it:

      # The signed-in user
      scope = MyApp.AgentRuntime.as("user_42")

      {:ok, _agent} = Wardrik.Agent.define(scope, "assistant", model: "anthropic:claude-haiku-4-5")

      {:ok, reply} = Wardrik.Agent.reply(scope, "assistant", "What's on today?")

  ## Configuration

  Each place overrides the one before it:

      # 1. config/runtime.exs
      config :my_app, MyApp.AgentRuntime, store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app"}

      # 2. The supervision tree
      children = [{MyApp.AgentRuntime, deployment: "production"}]

      # 3. init/1, for what's only known at runtime
      @impl Wardrik
      def init(config), do: {:ok, Keyword.put(config, :vault_keys, [System.fetch_env!("WARDRIK_KEY")])}

  See `start_link/1` for every option.
  """

  @behaviour Wardrik.Server

  use Supervisor

  alias Wardrik.Error
  alias Wardrik.Instance
  alias Wardrik.Operations.Dispatch
  alias Wardrik.Principal
  alias Wardrik.Scope
  alias Wardrik.Setup

  require Logger

  @typedoc "A person, or whom an agent works for. Build one with `principal/2`."
  @type principal() :: Wardrik.Principal.t()

  @entry {:or, [:atom, {:tuple, [:atom, :any]}]}
  @named {:or,
          [
            {:list, {:tuple, [{:or, [:atom, :string]}, :any]}},
            {:map, {:or, [:atom, :string]}, :any}
          ]}
  @timeout {:or, [:pos_integer, {:in, [:infinity]}]}

  @schema NimbleOptions.new!(
            name: [type: :atom, required: true, doc: "What Wardrik is reached by."],
            store: [
              type: {:or, [{:struct, Wardrik.Store}, {:tuple, [:atom, :keyword_list]}]},
              doc:
                "An `{adapter, opts}` tuple that says where agents and events are kept. In memory unless set."
            ],
            deployment: [
              type: :string,
              default: "local",
              doc: "The deployment's name in each event's `source`."
            ],
            policy: [
              type: {:or, [{:struct, Wardrik.Policy}, :keyword_list, {:map, :any, :any}]},
              doc: "The policy every agent is held to, such as `[deny: [\"shell/*\"]]`."
            ],
            vault_keys: [
              type: {:list, :string},
              default: [],
              doc: "Keys to seal secrets with. No secrets are kept without them."
            ],
            credentials: [
              type: @entry,
              doc: "Where tools get credentials, a `Wardrik.Credentials`. The vault unless set."
            ],
            broker: [
              type: :keyword_list,
              keys: Wardrik.Credentials.Broker.schema(),
              doc: """
              A service of your own that answers some credentials in place of the vault. See
              `Wardrik.Credentials.Broker`.
              """
            ],
            key_source: [
              type: @entry,
              doc: "Where code gets API keys, a `Wardrik.Keys`. The environment unless set."
            ],
            grants: [
              type: {:tuple, [:atom, :any]},
              doc:
                "Where OAuth grants come from, a `Wardrik.Vault.Grants`. `Wardrik.OAuth` unless set."
            ],
            oauth: [
              type: :keyword_list,
              doc: "Services people sign in to. Needs `:vault_keys`.",
              keys: [
                page: [
                  type: :string,
                  required: true,
                  doc: "Where sign-ins return, such as `\"https://agents.example.com/oauth\"`."
                ],
                resolver: [
                  type: :mod_arg,
                  doc: """
                  The `Wardrik.OAuth.Resolver` that gives each person's providers.
                  `Wardrik.OAuth.Apps` unless set.
                  """
                ],
                providers: [
                  type: {:list, {:tuple, [{:or, [:atom, :string]}, :keyword_list]}},
                  default: [],
                  doc: """
                  The deployment's OAuth apps, by name, each with the options of
                  `Wardrik.OAuth.Provider` except `:key`, and with its `:client_secret`. Held by
                  `"deployment"`. See `Wardrik.OAuth.Apps`.
                  """
                ],
                client_name: [
                  type: :string,
                  doc:
                    "The name that a service shows for each client that the deployment " <>
                      "registers. Unless set, it's the host of `:page`."
                ],
                req_options: [
                  type: :keyword_list,
                  default: [],
                  doc: "Extra options for every `Req` request."
                ]
              ]
            ],
            mcp: [
              type: {:list, {:tuple, [{:or, [:atom, :string]}, :keyword_list]}},
              default: [],
              doc:
                "MCP servers to start, such as `[github: [transport: ...]]`. See `Wardrik.MCP`."
            ],
            capabilities: [
              type: @named,
              default: [],
              doc: "Tools that definitions name, such as `[files: {MyApp.Files, []}]`."
            ],
            tool_sets: [
              type: @named,
              default: [],
              doc:
                ~s(Names that stand for several `tools` entries, such as `[assistant: ["self/*", "files"]]`.) <>
                  " A definition that lists `assistant` gets every entry in the set."
            ],
            policies: [
              type: @named,
              default: [],
              doc: "Policies that definitions name, such as `[careful: [ask: [\"github/*\"]]]`."
            ],
            defaults: [
              type: {:map, {:or, [:atom, :string]}, :any},
              default: %{},
              doc:
                "Defaults for every definition, such as `%{\"model\" => \"anthropic:claude-haiku-4-5\"}`."
            ],
            middleware: [type: {:list, @entry}, default: [], doc: "Wraps every agent's calls."],
            idle_timeout: [
              type: {:or, [:pos_integer, :float, {:in, [:infinity]}]},
              default: 900,
              doc: "Seconds a defined agent idles before it sleeps, or `:infinity`."
            ],
            approval_timeout: [
              type: {:or, [:pos_integer, {:in, [:infinity]}]},
              default: 259_200,
              doc: """
              Seconds an agent waits on a person before each call still waiting is rejected and the
              agent goes on. A person might need to approve a call or sign in. `259_200` (72 hours)
              unless set, or `:infinity` to wait for as long as it takes.
              """
            ],
            timezone: [
              type: {:custom, Wardrik.Triggers.Clock, :check_zone, []},
              default: "Etc/UTC",
              doc: """
              The deployment's IANA time zone, such as `"America/Los_Angeles"`. An agent works in
              this zone unless its definition sets `timezone`. A trigger, a workflow's schedule or a
              budget without a `timezone` of its own reads its times in it.
              """
            ],
            channels: [
              type: @named,
              default: [],
              doc: "Chat apps, such as `[slack: {WardrikSlack, opts}]`. See `Wardrik.Channel`."
            ],
            runners: [
              type: @named,
              default: [],
              doc: """
              Where the `run:` steps of workflow jobs run, by the name that a job's `runs-on`
              gives, such as `[local: {Wardrik.Runner.Local, root: "/var/lib/myapp/runs"}]`. See
              `Wardrik.Runner` and `Wardrik.Workflows.Engine`.
              """
            ],
            workflows: [
              type: @named,
              default: [],
              doc: """
              The deployment's workflows, by name, with the same fields as a workflow file. No owner
              can save a workflow with one of their names. See `Wardrik.Workflow` and
              `Wardrik.Workflows`.
              """
            ],
            open_suggestions: [
              type: :pos_integer,
              default: 3,
              doc: """
              How many open suggestions each agent, or each person who makes them, may have in
              one owner's suggestions. A new suggestion beyond the limit is refused until a person
              accepts or declines one. See `Wardrik.Suggestions`.
              """
            ],
            host_operations: [
              type: {:or, [:mod_arg, nil]},
              default: nil,
              doc: """
              A `Wardrik.HostOperations` with its config, for your app's operations that a
              suggestion's steps can name beside Wardrik's. `nil` for Wardrik's alone.
              """
            ],
            added_channels: [
              type: {:fun, 0},
              default: &Wardrik.Channels.Slots.none/0,
              doc: """
              Returns the chat apps added while Wardrik runs, such as
              `[{"support", {WardrikSlack, opts}}]`. Wardrik starts them after `:channels`, and
              again whenever they restart after a crash. `Wardrik.Channels.add/2` adds one more.
              """
            ],
            notify: [
              type: :keyword_list,
              default: [],
              doc: "Where notices go. See `Wardrik.Notify`."
            ],
            directory: [
              type: :mod_arg,
              doc: """
              A `{module, config}` tuple for the `Wardrik.AgentDirectory` that finds agents by
              name for workflow steps. Without one, a step names an agent by its ID.
              """
            ],
            declarations: [
              type: :mod_arg,
              doc: "Agents defined outside the API. See `Wardrik.Declarations`."
            ],
            resolver: [
              type: :mod_arg,
              required: true,
              doc:
                "A `{module, config}` tuple for the `Wardrik.Resolver` that assigns each agent to a user of your app. To try Wardrik without one, use `Wardrik.Resolver.Nobody`."
            ],
            triggers: [
              type: :keyword_list,
              default: [],
              doc: "Options for `Wardrik.Triggers`.",
              keys: [
                handoff: [
                  type: :mod_arg,
                  doc: "A `Wardrik.Triggers.Handoff` asked before a trigger asks its agent."
                ],
                req_options: [type: :keyword_list, doc: "`Req` options for reading feeds."],
                sources: [
                  type: {:list, :mod_arg},
                  doc:
                    "More `Wardrik.Triggers.Source`s that triggers may poll, each as `{module, opts}`. The feed source is always included."
                ],
                reconcile: [
                  type: @timeout,
                  doc: "Milliseconds between rereading every trigger, or `:infinity`."
                ]
              ]
            ],
            listeners: [
              type: {:list, @entry},
              default: [],
              doc: "Listeners to start. See `Wardrik.Listener`."
            ],
            sinks: [
              type: {:list, @entry},
              default: [],
              doc: "Where to send every kept event. See `Wardrik.Sink`."
            ],
            authorizer: [
              type: :mod_arg,
              required: true,
              doc:
                "A `{module, config}` tuple for the `Wardrik.Authorizer` that checks what each user may do. To try Wardrik without one, use `Wardrik.Authorizer.AllowAll`."
            ],
            retention: [type: @timeout, default: 30, doc: "Days events are kept, or `:infinity`."],
            backend: [
              type: {:tuple, [:atom, :keyword_list]},
              doc: "Where agents are kept. The store unless set."
            ],
            agents: [
              type: :keyword_list,
              default: [],
              doc: """
              Where agents run in a cluster, and how idle ones keep memory. Each new agent, and
              each one a lost node ran, starts on the node with the most room under these limits.
              """,
              keys: [
                max: [
                  type: {:or, [:pos_integer, {:in, [:infinity]}]},
                  default: :infinity,
                  doc: """
                  Most agents the deployment can define. Defining a new agent beyond it fails with
                  `forbidden`, and defining an agent again still works. Agents defined at the same
                  moment on different nodes can go past it by a few. Lowering it removes no agent.
                  """
                ],
                max_per_node: [
                  type: :pos_integer,
                  doc: """
                  Most agents and conversations a node runs. A node at it takes no more, so leave
                  room for a lost node's agents on the rest.
                  """
                ],
                max_memory: [
                  type: {:in, 1..100},
                  default: 85,
                  doc: """
                  Percent of the machine's memory above which a node takes no new agents. Memory
                  the system can reclaim, such as its file cache, counts as free. A node above it
                  still runs the agents it has, so a machine with too many awake agents refuses new
                  ones before it runs out of memory. Set `100` to turn it off. In a container with a
                  memory limit, it measures the machine's memory, not the limit, so set
                  `:max_per_node` there.
                  """
                ],
                max_cpu: [
                  type: :pos_integer,
                  doc: """
                  CPU percent above which a node takes no new agents. Above 100 counts a run queue
                  longer than the cores.
                  """
                ],
                hibernate_after: [
                  type: :pos_integer,
                  default: 15,
                  doc: """
                  Seconds an agent's process waits idle before it compacts its memory to the data
                  it keeps. A turn leaves garbage that an idle process would hold otherwise.
                  """
                ]
              ]
            ],
            discovery_interval_ms: [
              type: :pos_integer,
              doc: "Milliseconds between looks for agents no node runs. `30_000` unless set."
            ],
            trusted_workers: [
              type: :boolean,
              default: true,
              doc: """
              `false` to label every answer of a tool worker `"outside"`. If `true`, only the
              answers of tools annotated `openWorldHint: true`, and answers that a worker labels
              itself, carry labels. See `Wardrik.Workers`.
              """
            ],
            workers: [
              type: :keyword_list,
              default: [],
              keys: [*: [type: :keyword_list, keys: Wardrik.Workers.Endpoint.schema()]],
              doc: """
              Tool workers that your app serves at a URL, by name, such as
              `[shop: [url: "https://shop.example.com/wardrik/tools", secret: {:secret, "SHOP"}, scope: scope]]`.
              Wardrik posts each tool call to the URL, signed. See `Wardrik.Workers.Endpoint`.
              """
            ],
            http_hosts: [
              type: {:list, :string},
              default: [],
              doc: """
              Hosts that a worker's URL may reach over plain `http`, beyond private addresses and
              cluster services, such as `["tools.internal", "*.corp.example"]`. Restart the
              instance to change them. See `Wardrik.HTTPHosts`.
              """
            ],
            egress: [
              type: {:fun, 1},
              default: &Wardrik.Egress.public/1,
              doc: "Which URLs may be reached. See `Wardrik.Egress`."
            ],
            prices: [
              type: {:map, {:or, [:atom, :string]}, :keyword_list},
              default: %{},
              doc: """
              Model prices to use instead of the catalog's. See `Wardrik.Setup.price/2`. To set
              prices while Wardrik runs, use `Wardrik.Prices`.
              """
            ],
            model_options: [
              type: :keyword_list,
              default: [],
              doc: """
              `ReqLLM` options for every agent's model calls, such as `[temperature: 0.2]`. An
              agent's own `model_options` merge over them.
              """
            ],
            endpoints: [
              type: {:map, {:or, [:atom, :string]}, :keyword_list},
              default: %{},
              doc: """
              Models by name, each called at its own `base_url` with the API key named `key`.
              An agent whose `model` names one calls it there. See `WardrikCore.start_agent/2`'s
              `:endpoints`.

                  endpoints: %{"local" => [model: "vllm:LFM3-1.7B", base_url: "http://localhost:9931/v1"]}
              """
            ]
          )

  @derive {Inspect, except: [:vault_keys, :oauth, :mcp, :broker, :workers]}
  @enforce_keys [
    :name,
    :store,
    :vault_keys,
    :credentials,
    :broker,
    :key_source,
    :grants,
    :oauth,
    :mcp,
    :listeners,
    :sinks,
    :channels,
    :runners,
    :workflows,
    :open_suggestions,
    :host_operations,
    :added_channels,
    :notify,
    :directory,
    :declarations,
    :resolver,
    :defaults,
    :triggers,
    :deployment,
    :authorizer,
    :retention,
    :backend,
    :agents,
    :policy,
    :capabilities,
    :tool_sets,
    :policies,
    :middleware,
    :idle_timeout,
    :approval_timeout,
    :timezone,
    :trusted_workers,
    :workers,
    :egress,
    :prices,
    :model_options,
    :endpoints
  ]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          name: atom(),
          store: Wardrik.Store.t(),
          vault_keys: [String.t()],
          credentials: Wardrik.Context.entry() | nil,
          broker:
            %{
              url: String.t(),
              secret: String.t() | {:secret, String.t()},
              credentials: [String.t()],
              req_options: keyword(),
              fallback: Wardrik.Context.entry() | nil
            }
            | nil,
          key_source: Wardrik.Context.entry() | nil,
          grants: {module(), term()} | nil,
          oauth: keyword() | nil,
          mcp: [{atom() | String.t(), keyword()}],
          listeners: [module() | {module(), keyword()}],
          sinks: [module() | {module(), keyword()}],
          channels: %{String.t() => {module(), keyword()}},
          runners: %{String.t() => Wardrik.Runner.entry()},
          workflows: %{String.t() => map()},
          open_suggestions: pos_integer(),
          host_operations: {module(), term()} | nil,
          added_channels: (-> [{String.t(), {module(), keyword()}}]),
          notify: %{targets: %{String.t() => {module(), keyword()}}, retries: keyword()},
          directory: {module(), term()} | nil,
          declarations: {module(), term()} | nil,
          resolver: {module(), term()},
          defaults: map(),
          triggers: keyword(),
          deployment: String.t(),
          authorizer: {module(), term()},
          retention: pos_integer() | :infinity,
          backend: {module(), keyword()},
          policy: Wardrik.Policy.t() | nil,
          capabilities: %{String.t() => Wardrik.Context.entry()},
          tool_sets: %{String.t() => [String.t()]},
          policies: %{String.t() => Wardrik.Policy.t()},
          middleware: [Wardrik.Context.entry()],
          idle_timeout: number() | :infinity,
          approval_timeout: pos_integer() | :infinity,
          timezone: String.t(),
          trusted_workers: boolean(),
          workers: [Wardrik.Workers.Endpoint.t()],
          egress: (String.t() -> :ok | {:error, String.t()}),
          prices: %{String.t() => WardrikCore.price()},
          model_options: keyword(),
          endpoints: %{String.t() => WardrikCore.endpoint()},
          agents: keyword()
        }

  @doc """
  Sets options known only at runtime.

      @impl Wardrik
      def init(config), do: {:ok, Keyword.put(config, :vault_keys, [System.fetch_env!("WARDRIK_KEY")])}
  """
  @callback init(config :: keyword()) :: {:ok, keyword()}

  defmacro __using__(opts) do
    otp_app = Keyword.get(opts, :otp_app)
    Wardrik.Instance.using(otp_app)
  end

  @doc """
  Starts Wardrik. Raises `NimbleOptions.ValidationError` on a bad option.

      Wardrik.start_link(
        name: MyApp.AgentRuntime,
        authorizer: {MyApp.Authorizer, []},
        resolver: {MyApp.Agents, []},
        store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app"},
        vault_keys: [System.fetch_env!("WARDRIK_KEY")],
        policy: [deny: ["shell/*"]],
        prices: %{"zai_coding_plan:glm-5.1" => [priced_as: "zai:glm-5.1", markup: 0.1]}
      )

  Stores:

      store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app"}
      store: {Wardrik.Store.Ecto, repo: MyApp.Repo}
      store: {Wardrik.Store.Ecto, url: "postgres://user:pass@db.example.com/my_app"}

  ## Options

  #{NimbleOptions.docs(@schema)}
  """
  @spec start_link(keyword() | t()) :: Supervisor.on_start()
  def start_link(%__MODULE__{name: name} = wardrik),
    do: Supervisor.start_link(__MODULE__, wardrik, name: name)

  def start_link(opts) when is_list(opts) do
    opts
    |> new()
    |> start_link()
  end

  @doc false
  @spec new(keyword()) :: t()
  def new(opts) do
    opts
    |> NimbleOptions.validate!(@schema)
    |> check_http_hosts()
    |> Setup.wardrik()
  end

  defp check_http_hosts(opts) do
    for {name, endpoint} <- opts[:workers] do
      check_http_host(name, endpoint[:url], opts[:http_hosts])
    end

    opts
  end

  defp check_http_host(name, url, patterns) do
    case Wardrik.HTTPHosts.check(url, patterns) do
      {:ok, _url} ->
        :ok

      {:error, message} ->
        raise NimbleOptions.ValidationError, key: [:workers, name, :url], message: message
    end
  end

  @model_settings @schema.schema
                  |> Keyword.take([:prices, :model_options, :endpoints])
                  |> Enum.map(fn {name, option} -> {name, Keyword.delete(option, :default)} end)
                  |> NimbleOptions.new!()

  @doc """
  Replaces the `:prices`, `:model_options` or `:endpoints` of `instance` while it runs. Each is an
  option of `start_link/1`, and an option you leave out keeps its value.

      Wardrik.configure(MyApp.AgentRuntime,
        endpoints: %{"local" => [model: "vllm:LFM3-1.7B", base_url: "http://localhost:9931/v1"]}
      )

  Running agents use the new values from their next turn. An agent whose definition can't work with
  them, such as one whose `model` names an endpoint that is gone, keeps the old values until it
  sleeps, and the log says why. It changes this node only, and a restart of `instance` brings back
  the options that it started with. Raises `NimbleOptions.ValidationError` on a bad option.
  """
  @spec configure(atom(), keyword()) :: :ok
  def configure(instance, opts) do
    settings =
      opts
      |> NimbleOptions.validate!(@model_settings)
      |> Setup.model_settings()

    instance
    |> Instance.put_model_settings(settings)
    |> refresh_agents(instance)
  end

  defp refresh_agents(:unchanged, _instance), do: :ok

  defp refresh_agents(:changed, instance) do
    instance
    |> Instance.fetch!()
    |> Wardrik.Resolution.refresh(:all)
    |> Enum.each(&Logger.warning("An agent keeps its old model settings. #{&1}"))
  end

  @doc "Returns `start_link/1`'s options as a `NimbleOptions` schema."
  @spec schema() :: NimbleOptions.t()
  def schema, do: @schema

  @doc """
  Returns a principal, with attributes your authorizer may read.

      Wardrik.principal("user_42", %{name: "Maria"})
  """
  @spec principal(String.t(), map()) :: principal()
  def principal(id, attributes \\ %{}), do: %Principal{id: id, attributes: attributes}

  @doc """
  Returns the name of the API key `model` needs, or `nil`.

      Wardrik.key_name("zai_coding_plan:glm-5.1")
      #=> "ZAI_API_KEY"
  """
  @spec key_name(String.t()) :: String.t() | nil
  def key_name(model), do: Wardrik.Keys.key_name(model)

  @doc """
  Returns `model`'s price from the model catalog, in US dollars per million tokens, or `nil`.

      Wardrik.price("anthropic:claude-haiku-4-5")
      #=> [input: 1.0, output: 5.0, cache_read: 0.1, cache_write: 1.25]

  This is the catalog price. It ignores prices set with Wardrik's `:prices` option.
  """
  @spec price(LLMDB.Model.t() | String.t()) :: WardrikCore.price() | nil
  def price(model), do: WardrikCore.price(model)

  @doc "Returns `model`'s context window in tokens, from the model catalog, or `nil`."
  @spec context_window(LLMDB.Model.t() | String.t()) :: pos_integer() | nil
  def context_window(model), do: WardrikCore.context_window(model)

  @doc """
  Calls the context's model once. Use it inside a tool or middleware.

  The call goes through the agent's middleware, so its policies apply.

      summarizing = %{context | instructions: "Summarise this conversation.", tools: []}
      {:ok, summarized} = Wardrik.generate(summarizing)
      ReqLLM.Response.text(summarized.response)
      #=> "The user asked about..."

  Returns the context with `response` set and the reply added to `messages`. It doesn't stream.
  """
  @spec generate(Wardrik.Context.t()) :: Wardrik.Middleware.result()
  def generate(%Wardrik.Context{} = context), do: WardrikCore.generate(context)

  @doc """
  Asks the evaluation model `:model` each of `:questions` about `:state`. Use it inside a tool or
  middleware.

      questions = %{"urgent" => %{type: :boolean, instructions: "Is this urgent?"}}

      {:ok, %{"urgent" => %{"probability" => p}}, measurements} =
        Wardrik.evaluate(context,
          model: "typesafe:jev-latest",
          state: "The site is down.",
          questions: questions
        )

      context = Wardrik.Context.add_reported(context, measurements)

  Returns the answers, keyed by question name, and the call's measurements, such as tokens and
  cost. Add the measurements to the context with `Wardrik.Context.add_reported/2`.
  """
  @spec evaluate(Wardrik.Context.t(),
          model: String.t(),
          state: String.t() | map(),
          questions: map()
        ) :: {:ok, map(), %{atom() => number()}} | {:error, term()}
  def evaluate(%Wardrik.Context{} = context, args), do: WardrikCore.evaluate(context, args)

  @doc """
  Runs `prompt` as a single turn of a subagent and returns its reply. Use it inside a tool or
  middleware.

      {:ok, %{text: text, labels: labels}, measurements} =
        Wardrik.subagent(context, "Find this week's releases.", name: "researcher")

    * It uses the caller's model, middleware and tools, so the caller's policies apply.
    * Its events are recorded in the caller's run as `wardrik.subagent.*` events.
    * It returns `{:error, reason, measurements}` if it fails. Either way, add the measurements
      to the context with `Wardrik.Context.measure/2`.
    * It can't wait for a person's approval. If a tool call needs one, the subagent fails.

  ## Options

    * `:name` - the subagent's name, set as `context.subagent` while it runs. `"subagent"` by
      default.
    * `:instructions`, `:capabilities`, `:max_rounds` - replace the caller's.
    * `:except_tools` - tool names to leave out. `[]` by default.
    * `:timeout` - milliseconds before it fails with `:timeout`. `:infinity` by default.
  """
  @spec subagent(Wardrik.Context.t(), String.t(), keyword()) ::
          {:ok, %{text: String.t(), labels: [String.t()]}, map()} | {:error, term(), map()}
  def subagent(%Wardrik.Context{} = context, prompt, opts \\ []),
    do: WardrikCore.subagent(context, prompt, opts)

  @doc """
  Asks the agent an ask that a `Wardrik.Triggers.Handoff` took earlier. The handoff isn't called
  again.

      :asked = Wardrik.ask_handed_off(MyApp.AgentRuntime, ask)

  The agent gets the trigger's name and labels. Without the handoff, the agent gets the same name
  and labels. The ask's `:overlap` decides what happens when the agent is busy. Returns `:busy`
  when the agent wasn't asked because of it. To ask after the agent's current turn instead, set
  `overlap: :queue` first. Returns `:no_agent` if the agent can't be started.
  """
  @spec ask_handed_off(atom(), Wardrik.Triggers.Target.Ask.t()) :: :asked | :busy | :no_agent
  def ask_handed_off(instance, %Wardrik.Triggers.Target.Ask{} = ask) do
    wardrik = Instance.fetch!(instance)
    Wardrik.Triggers.Agents.ask(ask, wardrik)
  end

  @host_event_type ~r/^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$/

  @doc """
  Records an event of your own in the agent's event log. Use it inside a tool or middleware.

      :ok = Wardrik.record_event(context, "my_app.refund.issued", %{order_id: "A-1", usd: 40})

    * `type` is lowercase words joined by dots, starting with your app's or package's name.
      Types that start with `wardrik.` are Wardrik's own, and raise `ArgumentError`.
    * `data` is stored as JSON: atoms become strings, and structs become maps.
    * The event is kept like Wardrik's own events. Listeners, sinks and `events.list` get it,
      in the run the tool or middleware was called in.
  """
  @spec record_event(Wardrik.Context.t(), String.t(), map()) :: :ok
  def record_event(%Wardrik.Context{} = context, type, data) when is_map(data) do
    check_host_event_type!(type)
    encoded = Wardrik.EventLog.Encoder.Value.json(data)

    metadata = %{
      agent_id: context.agent_id,
      span: context.span,
      type: type,
      data: encoded
    }

    WardrikCore.Event.emit(context, [:wardrik, :event, :recorded], %{}, metadata)
  end

  defp check_host_event_type!("wardrik." <> _rest = type),
    do: raise(ArgumentError, "#{type} is a built-in event type. Use your own prefix.")

  defp check_host_event_type!(type) when is_binary(type) do
    if !Regex.match?(@host_event_type, type),
      do:
        raise(
          ArgumentError,
          "#{inspect(type)} isn't an event type. Use lowercase words joined by dots, such as \"my_app.refund.issued\"."
        )
  end

  @doc """
  Returns a cursor from the last sequence read in each `{agent, conversation}` log.

      Wardrik.cursor(%{{"agt_01JF8X5RQ2", nil} => 41, {"agt_01JF8X5RQ2", "C1"} => 3})
  """
  @spec cursor(%{Wardrik.EventLog.log() => non_neg_integer()}) :: String.t()
  def cursor(positions), do: Wardrik.EventLog.Cursor.encode(positions)

  @doc "Returns the positions in `cursor`, or `:error`. The reverse of `cursor/1`."
  @spec positions(String.t()) :: {:ok, %{Wardrik.EventLog.log() => non_neg_integer()}} | :error
  def positions(cursor) do
    case Wardrik.EventLog.Cursor.decode(cursor) do
      {:ok, positions} -> {:ok, positions}
      {:error, _reason} -> :error
    end
  end

  @doc """
  Checks a definition's `policy`. Returns `:ok` or why it's invalid.

      Wardrik.check_policy(%{"judge" => %{"questions" => [%{"question" => "Publish?"}]}})
      #=> {:error, "a question decides nothing; give it deny, ask or allow"}
  """
  @spec check_policy(map()) :: :ok | {:error, String.t()}
  def check_policy(policy) do
    case Wardrik.Policy.decode(policy) do
      {:ok, _policy} -> :ok
      {:error, message} -> {:error, message}
    end
  end

  @doc """
  Returns an operation's `input` with its `"owner"` named for `scope`. `"me"` names the scope's
  principal, so a caller can name their own without knowing how Wardrik names them. Every other
  owner names itself. Each operation's input passes through here before it's authorized.

      Wardrik.name_owner(Wardrik.as(MyApp.AgentRuntime, "acme/@cust_42"), %{"owner" => "me"})
      #=> %{"owner" => "acme/@cust_42"}
  """
  @spec name_owner(Scope.t(), map()) :: map()
  def name_owner(%Scope{principal: principal}, %{"owner" => "me"} = input),
    do: %{input | "owner" => principal.id}

  def name_owner(%Scope{}, input), do: input

  @doc """
  Returns the scope `principal` acts in. Every operation takes one.

      scope = Wardrik.as(MyApp.AgentRuntime, "user_42")

  ## Options

    * `:actor` - who acts for `principal`, such as `{:agent, id}` or `{:channel, name}`.
    * `:context` - what your authorizer may read. `%{}` unless set.
  """
  @spec as(atom() | t(), Principal.t() | String.t(), keyword()) :: Scope.t()
  def as(instance, principal, opts \\ []) do
    opts = Keyword.validate!(opts, actor: nil, context: %{})

    Scope.new(__MODULE__,
      wardrik: Instance.name(instance),
      principal: principal,
      actor: opts[:actor],
      context: opts[:context]
    )
  end

  @doc """
  Runs an operation by ID, with the protocol's JSON input.

      Wardrik.run(scope, "agent.ask", %{"agent" => "agt_01JF8X5RQ2", "content" => "What's on fire?"})
      #=> {:ok, %{"message" => %{"id" => "msg_Xq3f...", "cursor" => "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"}}}
  """
  @spec run(Scope.t(), String.t(), map()) :: {:ok, term()} | {:error, Error.t()}
  def run(%Scope{} = scope, id, input), do: Dispatch.run(scope, id, input)

  @impl Wardrik.Server
  def run(%Wardrik.Server.Request{scope: scope, operation: id, input: input}),
    do: run(scope, id, input)

  @doc """
  Streams an operation by ID. The stream yields `{event, cursor}` and follows new events.

      {:ok, stream} = Wardrik.stream(scope, "events.list", %{"agents" => ["agt_01JF8X5RQ2"]})
  """
  @spec stream(Scope.t(), String.t(), map()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def stream(%Scope{} = scope, id, input), do: Dispatch.stream(scope, id, input)

  @impl Wardrik.Server
  def stream(%Wardrik.Server.Request{scope: scope, operation: id, input: input}),
    do: stream(scope, id, input)

  @impl Wardrik.Server
  def follow(%Wardrik.Server.Follow{} = follow, opts) do
    opts =
      if follow.conversation,
        do: Keyword.put(opts, :conversation, follow.conversation),
        else: opts

    Wardrik.Answers.follow(follow.scope, follow.agent, follow.input, opts)
  end

  @impl Wardrik.Server
  def offer(%Wardrik.Server.Offer{scope: scope, tools: tools, since: since}),
    do: Wardrik.Workers.offer(scope, tools, since: since)

  @impl Wardrik.Server
  def answer(call, message), do: Wardrik.Workers.answer(call, message)

  @doc """
  Starts an agent from code, with `WardrikCore.start_agent/2`'s options and its own `:policy`.

  It's also held to what it resolves to, and Wardrik's `:policy`.

      Wardrik.start_agent(MyApp.AgentRuntime,
        agent_id: "agt_books",
        model: "anthropic:claude-haiku-4-5",
        policy: [ask: ["books/pay_bill"]]
      )
  """
  @spec start_agent(atom() | t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def start_agent(instance, opts) do
    wardrik = Instance.fetch!(instance)

    with {:ok, resolved} <-
           Wardrik.Resolver.resolve(wardrik, %Wardrik.Resolver.Request{
             agent: Keyword.fetch!(opts, :agent_id)
           }) do
      held =
        opts
        |> Keyword.put_new_lazy(:prices, fn -> Wardrik.Operations.Prices.all(wardrik) end)
        |> Wardrik.Resolution.hold(resolved)

      agents = agents(wardrik)
      WardrikCore.start_agent(agents, Setup.agent(wardrik, held))
    end
  end

  @doc """
  Resolves awake agents again. Returns a line for each it couldn't update.

      Wardrik.refresh(MyApp.AgentRuntime)
      Wardrik.refresh(MyApp.AgentRuntime, agents: ["agt_scout"])
      #=> []
  """
  @spec refresh(atom() | t(), keyword()) :: [String.t()]
  def refresh(instance, opts \\ []) do
    opts = Keyword.validate!(opts, [:agents])
    wardrik = Instance.fetch!(instance)
    Wardrik.Resolution.refresh(wardrik, refreshing(opts))
  end

  defp refreshing(agents: ids), do: ids
  defp refreshing([]), do: :all

  @doc """
  Starts `principal`'s sign-in to `provider`, or returns the one under way.

      Wardrik.sign_in(MyApp.AgentRuntime, "github", Wardrik.principal("user_42"))
      #=> {:ok, %{url: "https://github.com/login/oauth/authorize?..."}}

  Send the person to `url`. A device sign-in also gives the `code` to enter there. Needs `:oauth`.
  """
  @spec sign_in(atom() | t(), String.t(), Principal.t()) ::
          {:ok, %{required(:url) => String.t(), optional(:code) => String.t()}} | {:error, term()}
  def sign_in(instance, provider, %Principal{} = principal) do
    instance
    |> Instance.fetch!()
    |> oauth()
    |> Wardrik.OAuth.authorize(provider, principal)
  end

  @doc """
  Returns the browser sign-in whose URL carries `state` while it's under way: its `provider` and
  the `principal` it's for, whether they or an agent waiting on them started it. `:error` once
  it has ended, or without `:oauth`.

      Wardrik.fetch_sign_in(MyApp.AgentRuntime, "1lnrCkd...")
      #=> {:ok, %{provider: "github", principal: %Wardrik.Principal{id: "user_42"}}}
  """
  @spec fetch_sign_in(atom() | t(), String.t()) ::
          {:ok, %{provider: String.t(), principal: Principal.t()}} | :error
  def fetch_sign_in(instance, state) do
    case Instance.fetch!(instance) do
      %__MODULE__{oauth: nil} ->
        :error

      wardrik ->
        wardrik
        |> oauth()
        |> Wardrik.OAuth.fetch_sign_in(state)
        |> start()
    end
  end

  defp start({:ok, flow}), do: {:ok, Map.take(flow, [:provider, :principal])}
  defp start(:error), do: :error

  @doc """
  Returns whether `principal`'s sign-in to `provider` is under way.

      Wardrik.signing_in?(MyApp.AgentRuntime, "github", Wardrik.principal("user_42"))
      #=> true

  `false` once it's finished, declined or expired, and always without `:oauth`.
  """
  @spec signing_in?(atom() | t(), String.t(), Principal.t()) :: boolean()
  def signing_in?(instance, provider, %Principal{} = principal) do
    case Instance.fetch!(instance) do
      %__MODULE__{oauth: nil} ->
        false

      wardrik ->
        wardrik
        |> oauth()
        |> Wardrik.OAuth.signing_in?(provider, principal)
    end
  end

  @doc """
  Forgets the client Wardrik registered for the OAuth app `key`. Call it when you delete that app.

      :ok = Wardrik.forget_client(MyApp.AgentRuntime, "linear/app_1")
  """
  @spec forget_client(atom() | t(), String.t()) :: :ok | {:error, term()}
  def forget_client(instance, key) do
    instance
    |> Instance.fetch!()
    |> oauth()
    |> Wardrik.OAuth.forget_client(key)
  end

  @doc """
  Returns the sign-in pages' plug, to mount at `:oauth`'s `page`. `nil` without `:oauth`.

  `principal` is called with the conn, and returns who is at the browser, or `nil`.

      Wardrik.sign_in_pages(MyApp.AgentRuntime, {MyApp.Session, :principal, []})
  """
  @spec sign_in_pages(atom() | t(), mfa()) :: {module(), term()} | nil
  def sign_in_pages(instance, principal) do
    instance
    |> Instance.fetch!()
    |> pages(principal)
  end

  @doc """
  Finishes a browser sign-in from its callback `params`.

      Wardrik.finish_sign_in(MyApp.AgentRuntime, params, as: current_principal)
      #=> {:ok, %{provider: "github", principal: %Wardrik.Principal{id: "user_7"}}}

  For an app that serves the callback page itself. Only whoever started it can finish it.
  """
  @spec finish_sign_in(atom() | t(), map(), keyword()) ::
          {:ok, %{provider: String.t(), principal: Principal.t()}} | {:error, term()}
  def finish_sign_in(instance, params, opts) do
    instance
    |> Instance.fetch!()
    |> oauth()
    |> Wardrik.OAuth.finish(params, opts)
  end

  @doc "Returns Wardrik's OAuth Client ID Metadata Document. The sign-in pages serve it at `/client`."
  @spec client_document(atom() | t()) :: map()
  def client_document(instance) do
    instance
    |> Instance.fetch!()
    |> oauth()
    |> Wardrik.OAuth.client_document()
  end

  defp pages(%__MODULE__{oauth: nil}, _principal), do: nil

  defp pages(wardrik, principal),
    do: {Wardrik.OAuth.Plug, Wardrik.OAuth.Plug.init(oauth: oauth(wardrik), principal: principal)}

  @doc false
  @spec agents(t()) :: atom()
  def agents(%__MODULE__{name: name}), do: Module.concat(name, Agents)

  @doc false
  @spec events(t()) :: atom()
  def events(%__MODULE__{name: name}), do: Module.concat(name, Events)

  @doc false
  @spec vault(t()) :: atom()
  def vault(%__MODULE__{name: name}), do: Module.concat(name, Vault)

  @doc false
  @spec oauth(t()) :: atom()
  def oauth(%__MODULE__{name: name}), do: Module.concat(name, OAuth)

  @doc """
  Returns the name of the instance's `Wardrik.MCP`.

      Wardrik.MCP.put(Wardrik.mcp(MyApp.AgentRuntime), "acme:linear", opts)
  """
  @spec mcp(atom() | t()) :: atom()
  def mcp(%__MODULE__{name: name}), do: mcp(name)
  def mcp(name) when is_atom(name), do: Module.concat(name, MCP)

  @doc false
  @spec triggers(t()) :: atom()
  def triggers(%__MODULE__{name: name}), do: Module.concat(name, Triggers)

  @impl Supervisor
  def init(%__MODULE__{} = wardrik) do
    registry = {Registry, keys: :unique, name: Instance.registry(wardrik.name)}

    Supervisor.init([{Instance, wardrik}, registry | Wardrik.Children.children(wardrik)],
      strategy: :rest_for_one
    )
  end
end
