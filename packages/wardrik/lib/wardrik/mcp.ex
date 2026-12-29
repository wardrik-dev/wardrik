defmodule Wardrik.MCP do
  @moduledoc """
  Gives agents the tools of an MCP server.

  Many services, such as GitHub and Linear, offer their API to agents through a server that speaks MCP,
  the Model Context Protocol. When your agent connects to one, you don't write a tool for each API call.
  For tools that call your own code, write a `Wardrik.Capability` instead.

  Name the servers in Wardrik's `:mcp` option:

      mcp: [deepwiki: [transport: {:streamable_http, url: "https://mcp.deepwiki.com/mcp"}]]

  An agent then needs two things. Your `Wardrik.Resolver` lists the server in `:servers`, which says
  that the agent's user may use it. The agent's definition names the server's tools, such as
  `tools: ["deepwiki/*"]`. [MCP servers](servers.md) shows both. `Wardrik.Policy` decides which of those
  tools need an approval.

  ## Notes

    * The model sees each tool as `github__search_issues`.
    * Server options are in `Wardrik.MCP.Server`.
    * A server that's down offers no tools and is retried, up to a minute between tries.
    * Tools carry the server's hints as `Wardrik.Tool` annotations. A tool is `gated` unless
      it's read-only.
    * A server that can't be reached before a call is sent raises `Wardrik.Tool.UnavailableError`.
      The call didn't run, so it's retried whatever the tool's hints.
    * A server that fails transiently while it runs a call raises `Wardrik.MCP.UnavailableError`.
      The call may have run, so it's retried only if the tool is read-only or idempotent.
    * An error the tool returns reaches the model as the call's error.
    * An HTTP connection that sat idle for 10 seconds isn't reused, because proxies and servers
      close idle connections, and a request sent on a closed one fails.

  ## Telemetry

    * `[:wardrik_mcp, :tools]` when a server's tools change. Measurements: `:count` (`0` while
      down). Metadata: `:mcp`, `:server`.

  ## With WardrikCore alone

  `Wardrik` does this for you. Do it yourself only to use this part with `WardrikCore` and without
  `Wardrik`:

      children = [
        {Wardrik.MCP,
         name: MyApp.MCP,
         servers: [
           github: [transport: {:stdio, command: "github-mcp-server", args: ["stdio"]}],
           linear: [transport: {:streamable_http, url: "https://mcp.linear.app/mcp"}]
         ]}
      ]

      WardrikCore.start_agent(
        agent_id: "triage",
        model: "anthropic:claude-haiku-4-5",
        capabilities: [{Wardrik.MCP, name: MyApp.MCP, servers: [:github, :linear]}]
      )
  """
  @behaviour Wardrik.Capability

  use Supervisor

  alias Wardrik.MCP.Connection
  alias Wardrik.MCP.Servers

  @idle :timer.seconds(10)

  @options NimbleOptions.new!(
             name: [
               type: :atom,
               required: true,
               doc: "The name agents and functions reach it by."
             ],
             servers: [
               type: {:list, {:tuple, [{:or, [:atom, :string]}, :keyword_list]}},
               default: [],
               doc: "Servers to start with, each a name and options. See `Wardrik.MCP.Server`."
             ],
             store: [
               type: :any,
               doc:
                 "A `Wardrik.Store` for servers added at runtime. Without it, `add/3` only adds a server on this node."
             ],
             reconcile: [
               type: {:or, [:pos_integer, {:in, [:infinity]}]},
               default: :timer.minutes(1),
               doc: "Milliseconds between re-reads of the store, or `:infinity`."
             ],
             check: [
               type: {:or, [{:fun, 1}, nil]},
               doc: """
               Vets each URL of a server added at runtime, returning `:ok` or `{:error, reason}`.
               With a check, runtime servers must use HTTP.
               """
             ],
             secret: [
               type: {:or, [{:fun, 2}, nil]},
               doc: """
               Reads a secret a header names: `fun.(owner, name)` returns `{:ok, value}` or
               `{:error, reason}`.
               """
             ]
           )

  @doc """
  Starts `Wardrik.MCP` and connects to its servers.

  ## Options

  #{NimbleOptions.docs(@options)}
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    opts = NimbleOptions.validate!(opts, @options)
    Supervisor.start_link(__MODULE__, Map.new(opts), name: opts[:name])
  end

  @doc """
  Adds the server `name`, or replaces the server with that name and closes its connections.
  The options are those of `Wardrik.MCP.Server`. Give them as data, not functions. You can't
  replace a server given in `:servers`.

      :ok =
        Wardrik.MCP.put(MyApp.MCP, "linear",
          transport: {:streamable_http, url: "https://mcp.linear.app/mcp"},
          credential_name: "linear"
        )
  """
  @spec put(atom(), String.t(), keyword()) :: :ok | {:error, String.t()}
  def put(mcp, name, opts) when is_binary(name), do: Servers.put(mcp, name, opts)

  @doc """
  Removes the server `name` and closes its connections.

  Returns `{:error, :not_found}`, or `{:error, reason}` for a server given in `:servers`.
  """
  @spec remove(atom(), String.t()) :: :ok | {:error, :not_found | String.t()}
  def remove(mcp, name), do: Servers.remove(mcp, name)

  @doc """
  Reconnects the servers whose headers name a secret. Call it after the secret changes.

      :ok = Wardrik.MCP.reconnect(MyApp.MCP, owner: "acme", secret: "CRM_KEY")

  `owner: nil` matches servers with no `owner`.
  """
  @spec reconnect(atom(), owner: String.t() | nil, secret: String.t()) :: :ok
  def reconnect(mcp, args), do: Servers.reconnect(mcp, args)

  @doc """
  Closes the connections that act for `:principal`, a principal's id, with the credential
  `:credential`. Call it once the credential is revoked.

      :ok = Wardrik.MCP.disconnect(MyApp.MCP, credential: "github", principal: "user:maria")
  """
  @spec disconnect(atom(), credential: String.t(), principal: String.t()) :: :ok
  def disconnect(mcp, args) do
    credential = Keyword.fetch!(args, :credential)
    principal = Keyword.fetch!(args, :principal)

    for {name, %Wardrik.MCP.Server{credential_name: ^credential}} <- Servers.all(mcp),
        do: Connection.close(mcp, name, principal)

    :ok
  end

  @doc "Returns the names of all servers, sorted."
  @spec servers(atom()) :: [String.t()]
  def servers(mcp) do
    mcp
    |> Servers.all()
    |> Map.keys()
    |> Enum.sort()
  end

  @doc "Re-reads the store now, for servers added or removed on other nodes."
  @spec reconcile(atom()) :: :ok
  def reconcile(mcp), do: Servers.reconcile(mcp)

  @impl Supervisor
  def init(opts) do
    settings = %{
      mcp: opts.name,
      servers: opts.servers,
      store: put_scope(opts[:store]),
      reconcile: opts.reconcile,
      check: opts[:check],
      secret: opts[:secret]
    }

    children = [
      {Finch,
       name: Connection.finch(opts.name),
       pools: %{
         default: [conn_max_idle_time: @idle, conn_opts: [transport_opts: [inet6: true]]]
       }},
      {Registry, keys: :unique, name: Connection.registry(opts.name)},
      {DynamicSupervisor, name: Connection.supervisor(opts.name)},
      {Servers, settings}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp put_scope(nil), do: nil

  defp put_scope(store), do: Wardrik.Store.scope(store, "wardrik_mcp")

  @doc """
  Returns the tools of the named servers.

  ## Options

    * `:name` - required. The `Wardrik.MCP` name.
    * `:servers` - required. A server name or a list of them, such as `:github` or
      `["github", "linear"]`.
  """
  @impl Wardrik.Capability
  def tools(_context, opts) do
    mcp = Keyword.fetch!(opts, :name)

    opts
    |> Keyword.fetch!(:servers)
    |> List.wrap()
    |> Enum.flat_map(&Servers.tools(mcp, to_string(&1)))
  end
end

defmodule Wardrik.MCP.UnavailableError do
  @moduledoc """
  Raised when an MCP server fails transiently while it runs a call. The call may have run, so it's
  retried only if the tool is read-only or idempotent.

  `Wardrik.MCP` introduces MCP servers, and [MCP servers](servers.md) connects one.
  """
  defexception [:message]
end
