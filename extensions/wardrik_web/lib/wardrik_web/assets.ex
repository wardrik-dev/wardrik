defmodule WardrikWeb.Assets do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  @static Application.app_dir(:wardrik_web, "priv/static")
  @phoenix Application.app_dir(:phoenix, "priv/static/phoenix.min.js")
  @live_view Application.app_dir(:phoenix_live_view, "priv/static/phoenix_live_view.min.js")
  @scripts [@phoenix, @live_view, "#{@static}/prism.min.js", "#{@static}/wardrik_web.js"]

  @styles ["#{@static}/wardrik_web.css", "#{@static}/section_card.css"]

  for path <- @styles ++ @scripts, do: @external_resource(path)

  @js Enum.map_join(@scripts, "\n", &File.read!/1)
  @css Enum.map_join(@styles, "\n", &File.read!/1)

  @assets %{
    "app-#{Base.encode16(:crypto.hash(:md5, @js), case: :lower)}.js" => {"text/javascript", @js},
    "app-#{Base.encode16(:crypto.hash(:md5, @css), case: :lower)}.css" => {"text/css", @css}
  }

  @doc "Returns the names of the JavaScript and CSS files in a `{js, css}` tuple."
  @spec names() :: {String.t(), String.t()}
  def names do
    names = Map.keys(@assets)

    {Enum.find(names, &String.ends_with?(&1, ".js")),
     Enum.find(names, &String.ends_with?(&1, ".css"))}
  end

  @impl Plug
  def init(action), do: action

  @impl Plug
  def call(%Plug.Conn{path_params: %{"asset" => asset}} = conn, :show) do
    case Map.fetch(@assets, asset) do
      # Plug.CSRFProtection rejects JavaScript responses in a :browser pipeline.
      # This is a static file. Skip the check.
      {:ok, {type, body}} ->
        conn
        |> put_private(:plug_skip_csrf_protection, true)
        |> put_resp_content_type(type, nil)
        |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
        |> send_resp(200, body)
        |> halt()

      :error ->
        conn
        |> send_resp(404, "")
        |> halt()
    end
  end
end
