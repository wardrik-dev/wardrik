defmodule WardrikDaemon.HTTP do
  @moduledoc """
  The daemon's HTTP API. It serves its own routes, and passes every other request to `Wardrik.HTTP`.

      {WardrikDaemon.HTTP,
       wardrik: name,
       authenticator: {WardrikDaemon.Authenticator, store},
       store: store,
       orgs: orgs,
       config: config,
       docs: %WardrikDaemon.Docs{},
       editor: editor,
       health: %WardrikDaemon.Health{wardrik: name, dirs: dirs, env: env, store: store, vault: vault},
       port: 4747}

  | Route | Does |
  | --- | --- |
  | `GET`, `POST /v1/owners/{owner}/agents` | finds agents by `?name=`; makes one |
  | `GET /v1/owners/{owner}/ceilings` | an org's spend against each ceiling |
  | `POST /v1/owners/{owner}/packs/preview`, `POST /v1/owners/{owner}/packs` | shows what a pack does; installs it; see `WardrikDaemon.Packs` |
  | `GET /v1/owners/{owner}/computers` | the computers an owner's agents work in |
  | `PUT`, `DELETE /v1/owners/{owner}/computers/{name}` | saves or removes one; see `WardrikDaemon.OwnedComputers` |
  | `POST /v1/owners/{owner}/computers/{name}/prepare` | runs a computer's setup now, so agents' computers start in seconds |
  | `GET /v1/owners/{owner}/apis` | the HTTP APIs an owner's agents call |
  | `PUT`, `DELETE /v1/owners/{owner}/apis/{name}` | saves or removes one; see `WardrikDaemon.OwnedAPIs` |
  | `GET /v1/owners/{owner}/channels` | the chat apps an org or the deployment saved |
  | `PUT`, `DELETE /v1/owners/{owner}/channels/{name}` | saves or removes one; see `WardrikDaemon.OwnedChannels` |
  | `GET`, `DELETE /v1/owners/{owner}/data` | exports or erases what the deployment holds about a person; see `WardrikDaemon.PersonalData` |
  | `POST /v1/connections/{provider}/pair` | finishes a browser sign-in with its code |
  | `GET`, `PUT /v1/config` | the settings saved on the dashboard; see `WardrikDaemon.ConfigEditor` |
  | `GET /v1/health` | the checks of the deployment, and the secrets it needs; see `WardrikDaemon.Health` |
  | `GET`, `POST /v1/tokens`, `DELETE /v1/tokens/{id}` | tokens |
  | `POST /v1/tokens/web` | a sign-in link for the dashboard |
  | `PUT /v1/password` | sets the admin's password; see `WardrikDaemon.Password` |
  | `GET /v1/docs`, `GET /v1/docs/page` | searches and reads Wardrik's documentation; see `WardrikDaemon.Docs` |
  | `POST /mcp` | Wardrik's operations and these as MCP tools, with `priv/mcp_instructions.md` as the server's instructions; see `Wardrik.HTTP.MCP` |
  | `/web` | the dashboard; see `WardrikDaemon.Web` |
  | `GET /oauth/callback` | shows the code that finishes a browser sign-in |
  | `GET /v1/dump` | everything the store holds, for the admin alone; see `WardrikDaemon.Dump` |
  | `GET /health` | answers `200` while the daemon runs; takes no token |
  | `GET /ready` | answers `200` once the agents are defined and the store answers, else `503`; takes no token |
  | `GET /favicon.ico` | the icon that browsers show for the dashboard and the daemon's own pages; takes no token |

    * `priv/openapi.json` describes them. `WardrikDaemon.Operations` runs them.
    * `{owner}` is `acme`, `acme%2F%40jon` (a person) or `deployment`.
    * Tokens and permissions work as for Wardrik's routes. See `WardrikDaemon.Authenticator` and
      `WardrikDaemon.Authorizer`.
    * A request that the daemon passes to `Wardrik.HTTP` leaves the daemon's own options out of
      its assigns. A worker's WebSocket and an event stream keep their request for as long as they
      stay open, and the options would cost each of them about 80 KB.

  ## Options

    * `:wardrik` - required. The Wardrik it serves.
    * `:authenticator` - required. As `Wardrik.HTTP` takes it.
    * `:store` - required. The daemon's scope of the store.
    * `:orgs` - required. Where `WardrikDaemon.Orgs` reads orgs from.
    * `:config` - required. The `WardrikDaemon.Config`.
    * `:editor` - required. The `WardrikDaemon.ConfigEditor` that reads and saves settings.
    * `:health` - required. The `WardrikDaemon.Health` that checks the deployment.
    * `:web` - the dashboard's secret key base, or `nil` while it's off. See `WardrikDaemon.Web`.
    * `:docs` - required. A `WardrikDaemon.Docs` that says where the `docs` operations read the
      documentation.
    * `:retry` - milliseconds between tries for a port another node on this machine holds. It
      has the same meaning as `WardrikDaemon.Listener`'s `:retry`. Without it, a port that's taken
      fails the start.

  Other options go to Bandit, such as `:port` and `:ip`.
  """

  use Plug.Router, copy_opts_to_assign: :daemon

  alias Wardrik.Error
  alias Wardrik.HTTP.MCP
  alias Wardrik.HTTP.Response
  alias WardrikDaemon.Allowed
  alias WardrikDaemon.Connections
  alias WardrikDaemon.Dump
  alias WardrikDaemon.Operations
  alias WardrikDaemon.Running

  @own [:wardrik, :authenticator, :store, :orgs, :config, :web, :docs, :editor, :health]
  @request_id Plug.RequestId.init(http_header: "request-id")
  @instructions_path Application.app_dir(:wardrik_daemon, "priv/mcp_instructions.md")
  @external_resource @instructions_path
  @instructions File.read!(@instructions_path)
  @icon_path Application.app_dir(:wardrik_daemon, "priv/favicon.ico")
  @external_resource @icon_path
  @icon File.read!(@icon_path)
  @openapi_path Application.app_dir(:wardrik_daemon, "priv/openapi.json")
  @external_resource @openapi_path
  @openapi @openapi_path
           |> File.read!()
           |> JSON.decode!()
  @inputs Map.new(
            ~w(token_input pairing_input web_input),
            &{&1, JSV.build!(@openapi["components"]["schemas"][&1])}
          )

  @doc "Returns a child spec that serves with Bandit. Options not listed above go to Bandit."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    {retry, opts} = Keyword.pop(opts, :retry)
    {own, bandit} = Keyword.split(opts, @own)
    bandit = [plug: {__MODULE__, own}] ++ bandit

    if retry,
      do: WardrikDaemon.Listener.child_spec(bandit: bandit, retry: retry),
      else: Bandit.child_spec(bandit)
  end

  @doc "Returns the daemon's own routes as an OpenAPI description."
  @spec openapi() :: map()
  def openapi, do: @openapi

  @doc """
  Returns the daemon's operation `id`, with its `:method`, `:path` and `:parameters`, or `nil`.

      %{method: "post", path: "/v1/tokens"} =
        WardrikDaemon.HTTP.operation("tokens.create")
  """
  @spec operation(String.t()) :: Operations.operation() | nil
  def operation(id), do: Operations.get(id)

  @doc "Returns the daemon's own routes as `{method, path}` in OpenAPI's form."
  @spec routes() :: [{String.t(), String.t()}]
  def routes,
    do: for(%{method: method, path: path} <- Operations.list(), do: {method, path})

  @impl Plug
  def init(opts) do
    {wardrik, authenticator} =
      {Keyword.fetch!(opts, :wardrik), Keyword.fetch!(opts, :authenticator)}

    %{
      wardrik: wardrik,
      authenticator: authenticator,
      store: Keyword.fetch!(opts, :store),
      orgs: Keyword.fetch!(opts, :orgs),
      config: Keyword.fetch!(opts, :config),
      web: Keyword.get(opts, :web),
      docs: Keyword.fetch!(opts, :docs),
      editor: Keyword.fetch!(opts, :editor),
      health: Keyword.fetch!(opts, :health),
      http: Wardrik.HTTP.init(wardrik: wardrik, authenticator: authenticator)
    }
  end

  @proxied Plug.RewriteOn.init([:x_forwarded_proto])

  plug :match
  plug :dispatch

  get "/v1/owners/:owner/agents" do
    run_operation(conn, "agents.find", %{"owner" => owner})
  end

  post "/v1/owners/:owner/agents" do
    run_operation(conn, "agents.create", %{"owner" => owner})
  end

  post "/v1/owners/:owner/packs/preview" do
    run_operation(conn, "packs.preview", %{"owner" => owner})
  end

  post "/v1/owners/:owner/packs" do
    run_operation(conn, "packs.install", %{"owner" => owner})
  end

  get "/v1/owners/:owner/ceilings" do
    run_operation(conn, "ceilings.list", %{"owner" => owner})
  end

  get "/v1/owners/:owner/computers" do
    run_operation(conn, "computers.list", %{"owner" => owner})
  end

  put "/v1/owners/:owner/computers/:name" do
    run_operation(conn, "computers.put", %{"owner" => owner, "name" => name})
  end

  post "/v1/owners/:owner/computers/:name/prepare" do
    run_operation(conn, "computers.prepare", %{"owner" => owner, "name" => name})
  end

  delete "/v1/owners/:owner/computers/:name" do
    run_operation(conn, "computers.remove", %{"owner" => owner, "name" => name})
  end

  get "/v1/owners/:owner/apis" do
    run_operation(conn, "apis.list", %{"owner" => owner})
  end

  put "/v1/owners/:owner/apis/:name" do
    run_operation(conn, "apis.put", %{"owner" => owner, "name" => name})
  end

  delete "/v1/owners/:owner/apis/:name" do
    run_operation(conn, "apis.remove", %{"owner" => owner, "name" => name})
  end

  get "/v1/owners/:owner/channels" do
    run_operation(conn, "channels.list", %{"owner" => owner})
  end

  put "/v1/owners/:owner/channels/:name" do
    run_operation(conn, "channels.put", %{"owner" => owner, "name" => name})
  end

  delete "/v1/owners/:owner/channels/:name" do
    run_operation(conn, "channels.remove", %{"owner" => owner, "name" => name})
  end

  get "/v1/owners/:owner/data" do
    export_data(conn, owner)
  end

  delete "/v1/owners/:owner/data" do
    run_operation(conn, "person.erase", %{"owner" => owner})
  end

  post "/v1/connections/:provider/pair" do
    run_operation(conn, "connections.pair", %{"provider" => provider})
  end

  get "/v1/config" do
    run_operation(conn, "config.read", %{})
  end

  put "/v1/config" do
    run_operation(conn, "config.save", %{})
  end

  get "/v1/health" do
    run_operation(conn, "health.check", %{})
  end

  get "/v1/docs" do
    run_operation(conn, "docs.search", %{})
  end

  get "/v1/docs/page" do
    run_operation(conn, "docs.read", %{})
  end

  get "/v1/tokens" do
    run_operation(conn, "tokens.list", %{})
  end

  post "/v1/tokens" do
    run_operation(conn, "tokens.create", %{})
  end

  post "/v1/tokens/web" do
    run_operation(conn, "tokens.web", %{})
  end

  put "/v1/password" do
    run_operation(conn, "password.set", %{})
  end

  delete "/v1/tokens/:id" do
    run_operation(conn, "tokens.revoke", %{"id" => id})
  end

  get "/v1/dump" do
    conn = Plug.RequestId.call(conn, @request_id)
    daemon = conn.assigns.daemon

    with {:ok, scope} <- authenticate(conn, daemon),
         :ok <- Allowed.check_authorized(scope, "token.create", {:token, "user:admin"}) do
      send_dump(conn, daemon.store)
    else
      {:error, %Error{} = error} -> Response.error(conn, error)
    end
  end

  get "/health" do
    Response.json(conn, 200, %{"status" => "ok"})
  end

  get "/favicon.ico" do
    conn
    |> Plug.Conn.put_resp_content_type("image/x-icon", nil)
    |> Plug.Conn.put_resp_header("cache-control", "public, max-age=86400")
    |> Plug.Conn.send_resp(200, @icon)
  end

  get "/ready" do
    if Running.ready?(conn.assigns.daemon),
      do: Response.json(conn, 200, %{"status" => "ready"}),
      else: Response.json(conn, 503, %{"status" => "starting"})
  end

  # Wardrik's operations and the daemon's as tools.
  match "/mcp" do
    conn = Plug.RequestId.call(conn, @request_id)
    daemon = conn.assigns.daemon

    case authenticate(conn, daemon) do
      {:ok, scope} ->
        own =
          daemon
          |> Operations.new(scope)
          |> Operations.build_tools()

        tools = MCP.build_tools(scope) ++ own
        MCP.serve(conn, tools, instructions: @instructions, title: daemon.config.name)

      {:error, %Error{} = error} ->
        Response.error(conn, error)
    end
  end

  # The page can't tell who is at the browser, so it finishes nothing. See WardrikDaemon.Pairings.
  get "/oauth/callback" do
    conn = Plug.Conn.fetch_query_params(conn)

    case Connections.take_callback(conn.assigns.daemon, conn.query_params) do
      {:ok, %{provider: provider, code: code}} ->
        page(conn, 200, "Enter this code", """
        <p>To finish signing in to #{escape(provider)}, enter this code on the Connections page of
        the dashboard, or where you ran <code>wardrik connection connect</code>:</p>
        <p class="code">#{code}</p>
        <p>It works once, for 10 minutes. If you didn't start this sign-in, close this page.</p>
        """)

      {:error, :declined} ->
        page(conn, 400, "Sign-in didn't finish", "<p>The sign-in was declined.</p>")

      {:error, :unknown} ->
        page(conn, 404, "Sign-in not found", """
        <p>This sign-in has ended, or wasn't started here. Run
        <code>wardrik connection connect</code> again.</p>
        """)
    end
  end

  # The dashboard's pages, assets and socket. When the dashboard is off, /web returns not_found.
  match "/web/*_rest" do
    case conn.assigns.daemon.web do
      nil ->
        forward(conn)

      _key ->
        conn
        |> Plug.RewriteOn.call(@proxied)
        |> WardrikDaemon.Web.Endpoint.call([])
    end
  end

  match _ do
    forward(conn)
  end

  defp forward(%Plug.Conn{assigns: %{daemon: daemon} = assigns} = conn) do
    conn
    |> Map.put(:assigns, Map.delete(assigns, :daemon))
    |> Wardrik.HTTP.call(daemon.http)
  end

  defp send_dump(conn, store) do
    lines = Dump.read(store)
    send_lines(conn, lines)
  end

  defp export_data(conn, owner) do
    conn = Plug.RequestId.call(conn, @request_id)
    daemon = conn.assigns.daemon

    with {:ok, scope} <- authenticate(conn, daemon),
         operations = Operations.new(daemon, scope),
         {:ok, lines} <- Operations.run(operations, "person.export", %{"owner" => owner}) do
      encoded = Stream.map(lines, &[JSON.encode!(&1), "\n"])
      send_lines(conn, encoded)
    else
      {:error, %Error{} = error} -> Response.error(conn, error)
    end
  end

  defp send_lines(conn, lines) do
    conn =
      conn
      |> Plug.Conn.put_resp_content_type("application/x-ndjson")
      |> Plug.Conn.send_chunked(200)

    lines
    |> Stream.chunk_every(100)
    |> Enum.reduce_while(conn, &send_part/2)
  end

  defp send_part(lines, conn) do
    case Plug.Conn.chunk(conn, lines) do
      {:ok, conn} -> {:cont, conn}
      {:error, _closed} -> {:halt, conn}
    end
  end

  defp page(conn, status, title, body) do
    conn
    |> Plug.Conn.put_resp_content_type("text/html")
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.put_resp_header("referrer-policy", "no-referrer")
    |> Plug.Conn.send_resp(status, """
    <!doctype html>
    <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
    <title>#{title}</title>
    <style>body{font:16px system-ui;max-width:32rem;margin:4rem auto;padding:0 1rem}.code{font:2rem monospace;letter-spacing:.2rem}</style>
    </head><body><h1>#{title}</h1>#{body}</body></html>
    """)
  end

  defp escape(text) do
    text
    |> Plug.HTML.html_escape()
    |> IO.iodata_to_binary()
  end

  # Who asks is checked first, so a route answers 401 to anyone without a token, whatever they
  # ask for.
  defp run_operation(conn, id, params) do
    {conn, read} =
      conn
      |> Plug.RequestId.call(@request_id)
      |> Plug.Conn.fetch_query_params()
      |> read_whole_body()

    daemon = conn.assigns.daemon
    operation = Operations.get(id)

    with {:ok, scope} <- authenticate(conn, daemon),
         {:ok, body} <- decode_input(read, operation.body),
         input = Map.merge(body, Map.merge(read_query_input(conn, operation), params)),
         operations = Operations.new(daemon, scope),
         {:ok, output} <- Operations.run(operations, id, input) do
      send_output(conn, operation.status, output)
    else
      {:error, %Error{} = error} -> Response.error(conn, error)
    end
  end

  defp read_query_input(conn, %{parameters: parameters}),
    do:
      for(
        %{in: "query", name: name} <- parameters,
        Map.has_key?(conn.query_params, name),
        into: %{},
        do: {name, conn.query_params[name]}
      )

  defp read_whole_body(conn) do
    case Plug.Conn.read_body(conn) do
      {:ok, body, conn} -> {conn, {:ok, body}}
      {:more, _part, conn} -> {conn, :too_large}
    end
  end

  defp decode_input(_read, :none), do: {:ok, %{}}
  defp decode_input({:ok, ""}, :optional), do: {:ok, %{}}

  defp decode_input(:too_large, _kind),
    do: {:error, Error.new(:invalid_request, "Send a body of at most 8 MB.")}

  defp decode_input({:ok, body}, _kind) do
    case JSON.decode(body) do
      {:ok, %{} = input} -> {:ok, input}
      _unread -> {:error, Error.new(:invalid_request, "Send the body as JSON.")}
    end
  end

  defp authenticate(conn, %{wardrik: wardrik, authenticator: {module, opts}}) do
    request = %Wardrik.HTTP.Authenticator.Request{conn: conn, server: Wardrik, wardrik: wardrik}
    module.authenticate(request, opts)
  end

  @doc "Validates `input` against one of the daemon's input schemas, for example `server_input`."
  @spec validate_input(String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def validate_input(schema, input) do
    case JSV.validate(input, Map.fetch!(@inputs, schema)) do
      {:ok, input} -> {:ok, input}
      {:error, error} -> {:error, Error.new(:invalid_request, Exception.message(error))}
    end
  end

  @doc "Returns one of the daemon's input schemas as JSON Schema, for example `server_input`."
  @spec schema(String.t()) :: map()
  def schema(name), do: Map.fetch!(@openapi["components"]["schemas"], name)

  defp send_output(conn, status, nil), do: Plug.Conn.send_resp(conn, status, "")
  defp send_output(conn, status, body), do: Response.json(conn, status, body)
end
