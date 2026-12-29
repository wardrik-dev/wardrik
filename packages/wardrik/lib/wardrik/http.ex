defmodule Wardrik.HTTP do
  @moduledoc """
  Serves your agents over HTTP, so that a browser, a mobile app or a service in another language can use
  them.

  Inside your Elixir app, you call functions such as `Wardrik.Agent.ask/4`, and you don't need this
  module. It offers the same operations as a JSON API, with the same `Wardrik.Authorizer` check before
  each one. It also serves tool workers, chat apps and sign-in pages.

  You write one module, a `Wardrik.HTTP.Authenticator`, which finds the signed-in user of each request.
  [HTTP](http.md) sets it up.

  Start it in your supervision tree, on a port of its own:

      children = [
        MyApp.AgentRuntime,
        {Wardrik.HTTP,
         wardrik: MyApp.AgentRuntime, authenticator: {MyAppWeb.WardrikSession, []}, port: 4000}
      ]

  Or from your router:

      forward "/agents", Wardrik.HTTP,
        wardrik: MyApp.AgentRuntime,
        authenticator: {MyAppWeb.WardrikSession, []}

  ## Options

    * `:wardrik` - required. The module to serve, such as `MyApp.AgentRuntime`.
    * `:authenticator` - required. The `Wardrik.HTTP.Authenticator` that turns requests into scopes.
    * `:principal` - `{module, function, args}` that returns who is at the browser on sign-in
      pages. Without it, no sign-in finishes.
    * `:mcp` - `true` to serve the operations as MCP tools at `/mcp`. Off by default. See
      `Wardrik.HTTP.MCP`.
    * `:keepalive` - see `Wardrik.HTTP.Endpoint`.

  As a child it takes Bandit's options, such as `:port`, and needs `:bandit` in your deps.
  """

  @behaviour Plug

  alias Wardrik.HTTP.Endpoint

  @doc "Returns a child spec that serves Wardrik with Bandit."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    opts
    |> build_settings()
    |> Endpoint.child_spec()
  end

  @doc """
  Returns a `:body_reader` for `Plug.Parsers` that keeps the raw body for webhook signatures.

      plug Plug.Parsers, parsers: [:json], json_decoder: JSON, body_reader: Wardrik.HTTP.body_reader()
  """
  @spec body_reader() :: {module(), atom(), list()}
  def body_reader, do: {Wardrik.HTTP.BodyReader, :read_body, []}

  @impl Plug
  def init(opts) do
    opts
    |> build_settings()
    |> Endpoint.init()
  end

  @impl Plug
  def call(conn, settings), do: Endpoint.call(conn, settings)

  defp build_settings(opts) do
    {principal, opts} = Keyword.pop(opts, :principal, {__MODULE__, :nobody, []})

    opts
    |> Keyword.pop(:wardrik)
    |> build_settings_for(principal)
  end

  @doc false
  @spec nobody(Plug.Conn.t()) :: nil
  def nobody(_conn), do: nil

  defp build_settings_for({wardrik, opts}, principal)
       when is_atom(wardrik) and not is_nil(wardrik),
       do:
         [server: {Wardrik, wardrik}, sign_in: {Wardrik, :sign_in_pages, [wardrik, principal]}] ++
           opts

  defp build_settings_for(_none, _principal),
    do:
      raise(
        ArgumentError,
        "Give Wardrik.HTTP the :wardrik option, such as wardrik: MyApp.AgentRuntime."
      )
end
