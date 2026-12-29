defmodule Wardrik.HTTP.Endpoint do
  @schema NimbleOptions.new!(
            server: [
              type: {:tuple, [:atom, :atom]},
              required: true,
              doc:
                "The `Wardrik.Server` module and the instance name it runs, such as " <>
                  "`{Wardrik, MyApp.AgentRuntime}`."
            ],
            authenticator: [
              type: :mod_arg,
              required: true,
              doc:
                "A `{module, config}` tuple for the `Wardrik.HTTP.Authenticator` that says who each " <>
                  "request comes from."
            ],
            sign_in: [
              type: {:or, [:mfa, nil]},
              default: nil,
              doc:
                "`{module, function, args}` returning the `{plug, opts}` that serves sign-in " <>
                  "pages, or `nil`."
            ],
            mcp: [
              type: :boolean,
              default: false,
              doc:
                "Whether to serve the operations as MCP tools at `/mcp`. See `Wardrik.HTTP.MCP`."
            ],
            keepalive: [
              type: :pos_integer,
              default: 15_000,
              doc: "Milliseconds an idle event stream waits before sending a comment."
            ]
          )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Serves Wardrik's operations over HTTP, so that a browser, a mobile app or a service in another
  language can talk to your agents.

  Most apps don't use this module directly. They use `Wardrik.HTTP`, which fills in two of the
  options below: see [HTTP](http.md). Come here for the list of routes and options.

      children = [
        MyApp.AgentRuntime,
        {Wardrik.HTTP,
         wardrik: MyApp.AgentRuntime, authenticator: {MyAppWeb.WardrikSession, []}, port: 4000}
      ]

  Use `Wardrik.HTTP.Endpoint` itself to serve any `Wardrik.Server`:

      children = [
        {Wardrik.HTTP.Endpoint,
         server: {Wardrik, MyApp.AgentRuntime},
         authenticator: {MyAppWeb.WardrikSession, []},
         port: 4000}
      ]

  It's also a `Plug`, so your router can forward to it.

  ## Options

  #{NimbleOptions.docs(@schema)}

  As a child, it also takes Bandit's options, such as `:port` and `:ip`.

  ## Routes

  | Route | Serves |
  | --- | --- |
  | each operation's route | every operation in `WardrikProtocol` as JSON |
  | the same, with `Accept: text/event-stream` | streaming operations as server-sent events |
  | `GET /v1/openapi.json` | the OpenAPI document |
  | `GET /v1/workers` | the tool workers' WebSocket. See `Wardrik.HTTP.Worker`. |
  | `POST /mcp` | the operations as MCP tools, with `mcp: true`. See `Wardrik.HTTP.MCP`. |
  | `POST /v1/channels/{channel}/{path}` | a chat app's request, relayed to the channel and back |
  | `/oauth/*` | sign-in pages, from `:sign_in` |

    * `GET /v1/workers` without a WebSocket upgrade returns `426` once authenticated.
    * Every response has a `request-id` header, the request's own if it sent one.
    * If a request raises an exception whose `Plug.Exception` status is `503`, such as a store
      connection that the pool dropped, the response is an `unavailable` error with a
      `Retry-After` header.
  """

  @behaviour Plug

  use Plug.ErrorHandler

  import Plug.Conn

  alias Wardrik.Error
  alias Wardrik.HTTP.Authenticator
  alias Wardrik.HTTP.EventStream
  alias Wardrik.HTTP.Input
  alias Wardrik.HTTP.MCP
  alias Wardrik.HTTP.OfferAdapter
  alias Wardrik.HTTP.Response
  alias Wardrik.HTTP.Routes

  @own [:server, :authenticator, :sign_in, :mcp, :keepalive]
  @busy "The server is busy. Try again in a moment."
  @request_id Plug.RequestId.init(http_header: "request-id")

  @doc "Returns a child spec that serves with Bandit. Other options go to Bandit."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    {own, bandit} = Keyword.split(opts, @own)
    Bandit.child_spec([plug: {__MODULE__, NimbleOptions.validate!(own, @schema)}] ++ bandit)
  end

  @doc """
  Validates `opts`. Raises `NimbleOptions.ValidationError` if they're invalid.

  The function logs a deprecation warning in either of these cases:

    1. The `:authenticator` module doesn't define `name_principal/2`. See
       `Wardrik.HTTP.Authenticator`.
    2. The `:server` module defines only the deprecated `offer/2`. See
       `Wardrik.HTTP.OfferAdapter`.
  """
  @impl Plug
  def init(opts) do
    opts
    |> NimbleOptions.validate!(@schema)
    |> Map.new()
    |> put_name()
    |> put_offer()
  end

  defp put_name(%{authenticator: authenticator} = settings),
    do: Map.put(settings, :name, Authenticator.build_name(authenticator))

  defp put_offer(%{server: {server, _wardrik}} = settings),
    do: Map.put(settings, :offer, OfferAdapter.wrap(server))

  @impl Plug
  def call(conn, settings) do
    conn
    |> Plug.RequestId.call(@request_id)
    |> serve(settings)
  end

  @impl Plug.ErrorHandler
  def handle_errors(%Plug.Conn{status: 503} = conn, _error),
    do: Response.error(conn, Error.new(:unavailable, @busy))

  def handle_errors(conn, _error), do: conn

  defp serve(%Plug.Conn{method: "GET", path_info: ["v1", "openapi.json"]} = conn, _settings),
    do: Response.json(conn, 200, WardrikProtocol.openapi())

  defp serve(%Plug.Conn{method: "GET", path_info: ["v1", "workers"]} = conn, settings) do
    with {:ok, scope} <- authenticate(conn, settings),
         :ok <- upgradable(conn) do
      worker = %{
        scope: scope,
        alive?: alive?(conn, settings),
        keepalive: settings.keepalive,
        name: name_principal(scope, settings),
        offer: settings.offer
      }

      WebSockAdapter.upgrade(conn, Wardrik.HTTP.Worker, worker, [])
    else
      {:error, :upgrade_required} -> upgrade_required(conn)
      {:error, %Error{} = error} -> Response.error(conn, error)
    end
  end

  defp serve(%Plug.Conn{path_info: ["mcp"]} = conn, %{mcp: true} = settings) do
    case authenticate(conn, settings) do
      {:ok, scope} -> MCP.serve(conn, MCP.build_tools(scope))
      {:error, %Error{} = error} -> Response.error(conn, error)
    end
  end

  defp serve(%Plug.Conn{path_info: ["oauth" | rest]} = conn, %{sign_in: sign_in}),
    do: sign_in(conn, rest, pages(sign_in))

  defp serve(conn, settings) do
    with {:ok, segments} <- segments(conn.path_info),
         {:ok, operation, params} <- route(conn.method, segments),
         {:ok, scope} <- authenticate(conn, operation, settings),
         {:ok, input, conn} <- Input.build(conn, operation, params) do
      respond(conn, scope, operation, input, settings)
    else
      {:error, %Error{} = error} -> Response.error(conn, error)
    end
  end

  defp pages(nil), do: nil
  defp pages({module, function, args}), do: apply(module, function, args)

  defp sign_in(conn, _rest, nil), do: Response.error(conn, no_route())
  defp sign_in(conn, rest, {plug, opts}), do: Plug.forward(conn, rest, plug, opts)

  # Each segment is one parameter, whatever it holds once decoded.
  defp segments(path_info), do: {:ok, Enum.map(path_info, &URI.decode/1)}

  defp route(method, segments) do
    case Routes.match(method, segments) do
      {:ok, operation, params} -> {:ok, operation, params}
      :error -> {:error, no_route()}
    end
  end

  defp no_route, do: Error.new(:not_found, "There's no route here.")

  defp authenticate(_conn, %{subject: subject}, %{server: {module, wardrik}})
       when subject in ["hook", "channel"],
       do: {:ok, Wardrik.Scope.new(module, wardrik: wardrik, principal: "anonymous")}

  defp authenticate(conn, _operation, settings), do: authenticate(conn, settings)

  defp authenticate(conn, %{server: {server, wardrik}, authenticator: {module, opts}}),
    do:
      module.authenticate(
        %Authenticator.Request{conn: conn, server: server, wardrik: wardrik},
        opts
      )

  defp name_principal(scope, %{name: name}),
    do: fn principal -> name.(%Authenticator.Name{scope: scope, principal: principal}) end

  defp alive?(conn, settings), do: fn -> match?({:ok, _scope}, authenticate(conn, settings)) end

  defp upgradable(conn) do
    case WebSockAdapter.UpgradeValidation.validate_upgrade(conn) do
      :ok ->
        :ok

      {:error, _reason} ->
        {:error, :upgrade_required}
    end
  end

  defp upgrade_required(conn) do
    error = Error.new(:invalid_request, "Open /v1/workers as a WebSocket.")
    Response.json(conn, 426, Error.json(error))
  end

  defp respond(conn, scope, %{stream: true} = operation, input, settings) do
    case event_stream?(conn) do
      true -> stream(conn, scope, operation, resume(conn, input), settings)
      false -> Response.answer(conn, operation, Wardrik.Scope.run(scope, operation.id, input))
    end
  end

  defp respond(conn, scope, %{subject: "channel"} = operation, input, _settings),
    do: Response.relay(conn, Wardrik.Scope.run(scope, operation.id, input))

  defp respond(conn, scope, operation, input, _settings),
    do: Response.answer(conn, operation, Wardrik.Scope.run(scope, operation.id, input))

  defp event_stream?(conn) do
    conn
    |> get_req_header("accept")
    |> Enum.any?(&String.contains?(&1, "text/event-stream"))
  end

  defp resume(conn, input) do
    case get_req_header(conn, "last-event-id") do
      [cursor | _rest] -> Map.put_new(input, "after", cursor)
      [] -> input
    end
  end

  defp stream(conn, scope, operation, input, settings) do
    case Wardrik.Scope.stream(scope, operation.id, input) do
      {:ok, events} -> EventStream.serve(conn, events, stream_options(conn, input, settings))
      {:error, error} -> Response.error(conn, error)
    end
  end

  defp stream_options(conn, input, settings),
    do: [after: input["after"], keepalive: settings.keepalive, alive?: alive?(conn, settings)]
end
