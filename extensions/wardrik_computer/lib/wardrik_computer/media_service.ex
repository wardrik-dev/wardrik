defmodule WardrikComputer.MediaService do
  @schema [
    url: [
      type: :string,
      required: true,
      doc: "The service's address, such as `https://media.example.com/uploads`."
    ],
    token: [
      type: :string,
      doc: "The bearer token that the service accepts. Required unless `:keys` is set."
    ],
    keys: [
      type: {:tuple, [:atom, :any]},
      doc:
        "A `{module, opts}` tuple for the `Wardrik.Keys` module that gives the token. Each request asks it for the key `MEDIA_TOKEN`, for `:principal`, so a new token works at once."
    ],
    principal: [
      type: {:struct, Wardrik.Principal},
      doc: "Who the keys from `:keys` belong to. Required with `:keys`."
    ],
    req_options: [
      type: :keyword_list,
      default: [],
      doc: "Merged into every `Req` request."
    ]
  ]

  @options NimbleOptions.new!(@schema)

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Asks an HTTP service where to keep the images and videos agents share. Use it when the deployment
  shouldn't hold a bucket's keys.

      storage:
        {WardrikComputer.MediaService,
         url: "https://media.acme.com/uploads",
         token: System.fetch_env!("MEDIA_TOKEN")}

  Each request has the token in its `authorization` header in the form `Bearer TOKEN`. The
  service answers two requests at `url`:

    * `POST` creates an upload. The body is the file's name, media type and size:

          {"name": "login.png", "type": "image/png", "bytes": 48213}

      The service answers `200` or `201` with the fields of `WardrikComputer.Upload`:

          {"url": "https://...", "headers": {"content-type": "image/png"}, "link": "https://..."}

      The computer sends the file to `url` in a `PUT` request with `headers`. People open the file at
      `link`, without signing in. If the service deletes the file later, its answer also has
      `expires_at`, such as `"2027-01-14T09:30:00Z"`. The agent's Markdown then gives that date.

      To refuse a file, the service answers another status. If that answer has an `error` text, the
      agent reads it.

    * `GET` checks the token. The service answers `200` if it accepts the token.

  The service deletes old files itself.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour WardrikComputer.Storage

  alias WardrikComputer.Key
  alias WardrikComputer.Media
  alias WardrikComputer.Storage
  alias WardrikComputer.Upload

  @token %Key{name: "MEDIA_TOKEN", option: :token, when_missing: "Files can't be shared"}

  @doc "Returns the options' schema."
  @spec schema() :: keyword()
  def schema, do: @schema

  @doc "Returns the keys that the service needs."
  @spec keys() :: [Key.t()]
  def keys, do: [@token]

  @impl Storage
  def create_upload(%Media{} = media, opts) do
    with {:ok, body} <- request(opts, method: :post, json: Map.from_struct(media)),
         do: parse_upload(body)
  end

  @impl Storage
  def delete_expired(_opts), do: {:ok, 0}

  @impl Storage
  def check(opts) do
    with {:ok, _body} <- request(opts, method: :get), do: {:ok, "answers"}
  end

  defp request(opts, request) do
    opts = NimbleOptions.validate!(opts, @options)

    case Key.fetch(@token, opts) do
      {:ok, token} -> send_request(token, request, opts)
      {:error, reason} -> {:error, Key.explain(@token, reason)}
    end
  end

  defp send_request(token, request, opts) do
    [url: opts[:url], auth: {:bearer, token}, redirect: false]
    |> Keyword.merge(request)
    |> Keyword.merge(opts[:req_options])
    |> Req.request()
    |> parse_answer()
  end

  defp parse_answer({:ok, %Req.Response{status: status, body: body}}) when status in [200, 201],
    do: {:ok, body}

  defp parse_answer({:ok, %Req.Response{status: status, body: %{"error" => why}}})
       when is_binary(why),
       do: {:error, "The media service answered #{status}: #{why}"}

  defp parse_answer({:ok, %Req.Response{status: status}}),
    do: {:error, "The media service answered #{status}."}

  defp parse_answer({:error, error}),
    do: {:error, "The media service didn't answer: #{Exception.message(error)}"}

  defp parse_upload(%{"url" => url, "link" => link} = body)
       when is_binary(url) and is_binary(link) do
    with {:ok, expires_at} <- parse_time(body["expires_at"]) do
      headers = Enum.to_list(body["headers"] || %{})
      {:ok, %Upload{url: url, link: link, headers: headers, expires_at: expires_at}}
    end
  end

  defp parse_upload(_body),
    do: {:error, "The media service's answer has no url and link for the file."}

  defp parse_time(nil), do: {:ok, nil}

  defp parse_time(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _offset} -> {:ok, time}
      {:error, _reason} -> {:error, "The media service's expires_at isn't an ISO 8601 time."}
    end
  end
end
