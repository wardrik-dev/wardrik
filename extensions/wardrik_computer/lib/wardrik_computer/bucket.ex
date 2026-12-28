defmodule WardrikComputer.Bucket do
  @schema [
    bucket: [type: :string, required: true, doc: "The bucket's name."],
    endpoint: [
      type: :string,
      required: true,
      doc: "Where the S3 API is, such as `https://<account>.r2.cloudflarestorage.com`."
    ],
    region: [type: :string, default: "auto", doc: "The bucket's region."],
    access_key_id: [
      type: :string,
      doc: "The access key's ID. Required unless `:keys` is set."
    ],
    secret_access_key: [
      type: :string,
      doc: "The secret access key. Required unless `:keys` is set."
    ],
    keys: [
      type: {:tuple, [:atom, :any]},
      doc:
        "A `{module, opts}` tuple for the `Wardrik.Keys` module that gives the access key. Each request asks it for the keys `MEDIA_ACCESS_KEY_ID` and `MEDIA_SECRET_ACCESS_KEY`, for `:principal`, so new ones work at once."
    ],
    principal: [
      type: {:struct, Wardrik.Principal},
      doc: "Who the keys from `:keys` belong to. Required with `:keys`."
    ],
    public_url: [
      type: :string,
      required: true,
      doc: "Where anyone can read the bucket's files, such as `https://media.example.com`."
    ],
    prefix: [
      type: :string,
      default: "wardrik-media",
      doc: "The folder in the bucket. Give each deployment that shares a bucket its own."
    ],
    keep_days: [
      type: :pos_integer,
      default: 30,
      doc: "How many days a file is kept. It's deleted after that."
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
  Keeps the images and videos agents share in an S3 bucket, such as one on AWS S3 or Cloudflare R2.

      storage:
        {WardrikComputer.Bucket,
         bucket: "acme-media",
         endpoint: "https://<account>.r2.cloudflarestorage.com",
         access_key_id: System.fetch_env!("MEDIA_ACCESS_KEY_ID"),
         secret_access_key: System.fetch_env!("MEDIA_SECRET_ACCESS_KEY"),
         public_url: "https://media.acme.com"}

    * **Anyone with a link can open the file**, without signing in, until it's deleted. GitHub
      shows an image in a pull request only if that's so. Each link has 160 random bits, so nobody
      can guess one. Turn on public reads for the bucket, but not public listing.
    * The key needs to read, write, list and delete objects in this bucket only.
    * An upload link works for #{div(600, 60)} minutes, for one file of one type and size.
    * Files are deleted after `:keep_days`, at the next sweep. Only files with names this module
      makes are deleted, so other files in the bucket are safe.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour WardrikComputer.Storage

  alias WardrikComputer.Key
  alias WardrikComputer.Media
  alias WardrikComputer.Storage
  alias WardrikComputer.Upload

  @upload_seconds 600
  @random_bytes 20
  @when_missing "Files can't be shared"
  @keys [
    %Key{name: "MEDIA_ACCESS_KEY_ID", option: :access_key_id, when_missing: @when_missing},
    %Key{name: "MEDIA_SECRET_ACCESS_KEY", option: :secret_access_key, when_missing: @when_missing}
  ]

  @doc "Returns the options' schema."
  @spec schema() :: keyword()
  def schema, do: @schema

  @doc "Returns the keys that the bucket needs."
  @spec keys() :: [Key.t()]
  def keys, do: @keys

  @impl Storage
  def create_upload(%Media{} = media, opts) do
    with {:ok, opts} <- read_options(opts), do: {:ok, build_upload(media, opts)}
  end

  defp build_upload(media, opts) do
    key = build_key(media, opts)
    headers = [{"content-length", to_string(media.bytes)}, {"content-type", media.type}]
    now = DateTime.utc_now()

    %Upload{
      url: sign_url(:put, object_url(opts, key), headers, now, opts),
      headers: [{"content-type", media.type}],
      link: String.trim_trailing(opts[:public_url], "/") <> "/" <> key,
      expires_at: DateTime.add(now, opts[:keep_days], :day)
    }
  end

  @impl Storage
  def delete_expired(opts) do
    with {:ok, opts} <- read_options(opts),
         {:ok, objects} <- list(opts, nil, []) do
      before = DateTime.add(DateTime.utc_now(), -opts[:keep_days], :day)

      objects
      |> Enum.filter(&expired?(&1, before, opts))
      |> delete_each(opts)
    end
  end

  @impl Storage
  def check(opts) do
    with {:ok, opts} <- read_options(opts),
         {:ok, objects} <- list(opts, nil, []) do
      count = Enum.count(objects, &ours?(&1, opts))
      {:ok, "answers, with #{count} shared #{if count == 1, do: "file", else: "files"}"}
    end
  end

  @doc "Returns `url` signed for `method`, so the request needs no other key for #{@upload_seconds} seconds."
  @spec sign_url(atom(), String.t(), [{String.t(), String.t()}], DateTime.t(), keyword()) ::
          String.t()
  def sign_url(method, url, headers, now, opts) do
    uri = URI.parse(url)
    time = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    scope = "#{Calendar.strftime(now, "%Y%m%d")}/#{opts[:region]}/s3/aws4_request"
    headers = Enum.sort([{"host", host(uri)} | headers])
    signed = Enum.map_join(headers, ";", &elem(&1, 0))

    query =
      encode_query([
        {"X-Amz-Algorithm", "AWS4-HMAC-SHA256"},
        {"X-Amz-Credential", "#{opts[:access_key_id]}/#{scope}"},
        {"X-Amz-Date", time},
        {"X-Amz-Expires", to_string(opts[:expires] || @upload_seconds)},
        {"X-Amz-SignedHeaders", signed}
      ])

    request =
      Enum.join(
        [
          String.upcase(to_string(method)),
          uri.path,
          query,
          Enum.map_join(headers, fn {name, value} -> "#{name}:#{value}\n" end),
          signed,
          "UNSIGNED-PAYLOAD"
        ],
        "\n"
      )

    text = Enum.join(["AWS4-HMAC-SHA256", time, scope, hash(request)], "\n")
    "#{url}?#{query}&X-Amz-Signature=#{sign(text, scope, opts[:secret_access_key])}"
  end

  defp read_options(opts) do
    opts = NimbleOptions.validate!(opts, @options)
    Enum.reduce_while(@keys, {:ok, opts}, &put_key/2)
  end

  defp put_key(key, {:ok, opts}) do
    case Key.fetch(key, opts) do
      {:ok, value} -> {:cont, {:ok, Keyword.put(opts, key.option, value)}}
      {:error, reason} -> {:halt, {:error, Key.explain(key, reason)}}
    end
  end

  defp sign(text, scope, secret) do
    scope
    |> String.split("/")
    |> Enum.reduce("AWS4" <> secret, &hmac(&2, &1))
    |> hmac(text)
    |> Base.encode16(case: :lower)
  end

  defp hmac(key, text), do: :crypto.mac(:hmac, :sha256, key, text)

  defp hash(text) do
    :sha256
    |> :crypto.hash(text)
    |> Base.encode16(case: :lower)
  end

  defp encode_query(pairs) do
    Enum.map_join(pairs, "&", fn {name, value} ->
      name <> "=" <> URI.encode(value, &URI.char_unreserved?/1)
    end)
  end

  defp host(%URI{host: host, port: port, scheme: scheme}) do
    if port == URI.default_port(scheme), do: host, else: "#{host}:#{port}"
  end

  defp build_key(media, opts) do
    random =
      @random_bytes
      |> :crypto.strong_rand_bytes()
      |> Base.encode32(case: :lower, padding: false)

    Enum.join([opts[:prefix], random, clean_name(media.name)], "/")
  end

  defp clean_name(name) do
    name
    |> String.replace(~r/[^A-Za-z0-9._-]+/, "-")
    |> String.slice(-80, 80)
  end

  defp object_url(opts, key),
    do: "#{String.trim_trailing(opts[:endpoint], "/")}/#{opts[:bucket]}/#{key}"

  defp expired?(object, before, opts),
    do: ours?(object, opts) and DateTime.before?(object.modified, before)

  defp ours?(%{key: key}, opts),
    do: key =~ ~r/\A#{Regex.escape(opts[:prefix])}\/[a-z2-7]{32}\/[A-Za-z0-9._-]+\z/

  defp delete_each(objects, opts) do
    Enum.reduce_while(objects, {:ok, 0}, fn object, {:ok, count} ->
      case request(opts, method: :delete, url: object_url(opts, object.key)) do
        {:ok, _body} -> {:cont, {:ok, count + 1}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp list(opts, token, found) do
    params =
      [{"list-type", "2"}, {"prefix", opts[:prefix] <> "/"}] ++
        if(token, do: [{"continuation-token", token}], else: [])

    url = "#{String.trim_trailing(opts[:endpoint], "/")}/#{opts[:bucket]}"

    with {:ok, body} <- request(opts, method: :get, url: url, params: params) do
      {objects, next} = parse_list(body)
      if next, do: list(opts, next, objects ++ found), else: {:ok, objects ++ found}
    end
  end

  defp request(opts, request) do
    [
      aws_sigv4: [
        access_key_id: opts[:access_key_id],
        secret_access_key: opts[:secret_access_key],
        region: opts[:region],
        service: :s3
      ],
      decode_body: false
    ]
    |> Keyword.merge(request)
    |> Keyword.merge(opts[:req_options])
    |> Req.request()
    |> answer(opts)
  end

  defp answer({:ok, %Req.Response{status: status, body: body}}, _opts) when status in 200..299,
    do: {:ok, body}

  defp answer({:ok, %Req.Response{status: status}}, opts),
    do: {:error, "The bucket #{opts[:bucket]} answered #{status}."}

  defp answer({:error, error}, opts),
    do: {:error, "The bucket #{opts[:bucket]} didn't answer: #{Exception.message(error)}"}

  defp parse_list(body) do
    {document, _rest} =
      body
      |> :binary.bin_to_list()
      |> :xmerl_scan.string(quiet: true)

    objects =
      for object <- :xmerl_xpath.string(~c"//*[local-name()='Contents']", document) do
        {:ok, modified, 0} =
          object
          |> read_text(~c"LastModified")
          |> DateTime.from_iso8601()

        %{key: read_text(object, ~c"Key"), modified: modified}
      end

    case read_text(document, ~c"NextContinuationToken") do
      "" -> {objects, nil}
      next -> {objects, next}
    end
  end

  defp read_text(node, name) do
    {:xmlObj, :string, text} =
      :xmerl_xpath.string(~c"string(.//*[local-name()='" ++ name ++ ~c"'])", node)

    to_string(text)
  end
end
