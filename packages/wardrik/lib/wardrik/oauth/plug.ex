defmodule Wardrik.OAuth.Plug do
  @moduledoc """
  Serves the sign-in pages. Mount it at `Wardrik.OAuth`'s `page`.

  [Credentials](credentials.md) introduces sign-in.

      forward "/oauth", Wardrik.OAuth.Plug,
        oauth: MyApp.OAuth,
        principal: {MyApp.Session, :principal, []}

  ## Paths

    * `GET /callback` - finishes a browser sign-in.
    * `GET /device/:id` - shows a device sign-in's code and where to enter it.
    * `GET /client` - the Client ID Metadata Document for Wardrik's `client_id`.

  ## Options

    * `:oauth` - required. The `Wardrik.OAuth` name.
    * `:principal` - required. `{module, function, args}`, called with the conn, then `args`.
      Returns the `Wardrik.Principal` signed in at the browser, or `nil`. Only they can
      finish their own sign-in. See `Wardrik.OAuth.finish/3`.
  """

  @behaviour Plug

  import Plug.Conn

  alias Plug.HTML

  @impl Plug
  def init(opts) do
    {module, function, args} = Keyword.fetch!(opts, :principal)
    %{oauth: Keyword.fetch!(opts, :oauth), principal: {module, function, args}}
  end

  @impl Plug
  def call(%Plug.Conn{method: "GET", path_info: ["callback"]} = conn, %{oauth: oauth} = opts) do
    conn = fetch_query_params(conn)

    case principal(conn, opts) do
      nil ->
        page(conn, 401, "Sign-in didn't finish", build_unknown_message())

      principal ->
        render_outcome(conn, Wardrik.OAuth.finish(oauth, conn.query_params, as: principal))
    end
  end

  def call(%Plug.Conn{method: "GET", path_info: ["device", id]} = conn, %{oauth: oauth}) do
    case Wardrik.OAuth.flow(oauth, id) do
      {:ok, %{user_code: code, verification_uri: uri, provider: provider}} ->
        page(conn, 200, "Sign in to #{escape(provider)}", """
        <p>Enter this code:</p>
        <p class="code">#{escape(code)}</p>
        <p><a href="#{escape(uri)}">#{escape(uri)}</a></p>
        """)

      :error ->
        page(conn, 404, "Sign-in not found", build_ended_message())
    end
  end

  def call(%Plug.Conn{method: "GET", path_info: ["client"]} = conn, %{oauth: oauth}) do
    document = Wardrik.OAuth.client_document(oauth)

    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> send_resp(200, JSON.encode!(document))
  end

  def call(conn, _opts), do: send_resp(conn, 404, "Not found")

  defp principal(conn, %{principal: {module, function, args}}),
    do: apply(module, function, [conn | args])

  defp render_outcome(conn, outcome) do
    case outcome do
      {:ok, %{provider: provider}} ->
        page(
          conn,
          200,
          "Signed in",
          "You're signed in to #{escape(provider)}. You can close this tab."
        )

      {:error, reason} ->
        page(conn, 400, "Sign-in didn't finish", fail(reason))
    end
  end

  defp fail({:refused, _error}), do: "The sign-in was declined."
  defp fail(:no_such_flow), do: build_ended_message()

  defp fail(:wrong_principal),
    do: "Someone else started this sign-in, so it can't connect your account."

  defp fail(_reason), do: "The sign-in couldn't be finished. Ask again to start a new one."

  defp build_unknown_message,
    do: "This page can't tell who you are. Sign in to the app that sent you here, and ask again."

  defp build_ended_message,
    do: "This sign-in has ended, or was already used. Ask again to start a new one."

  defp page(conn, status, title, body) do
    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(status, """
    <!doctype html>
    <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
    <title>#{title}</title>
    <style>body{font:16px system-ui;max-width:32rem;margin:4rem auto;padding:0 1rem}.code{font:2rem monospace;letter-spacing:.2rem}</style>
    </head><body><h1>#{title}</h1>#{body}</body></html>
    """)
  end

  defp escape(text) do
    text
    |> HTML.html_escape()
    |> IO.iodata_to_binary()
  end
end
