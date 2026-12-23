defmodule WardrikComputer.Share do
  @moduledoc false

  alias WardrikComputer.Command
  alias WardrikComputer.Media
  alias WardrikComputer.Output
  alias WardrikComputer.Script

  @largest 100_000_000
  @read_timeout :timer.seconds(60)
  @upload_timeout :timer.minutes(6)

  @doc "Uploads the image or video at `path` from the computer `id`. Returns its link."
  @spec create(String.t(), String.t(), {module(), term()}, {module(), keyword()}) ::
          {:ok, map()} | {:error, String.t()}
  def create(path, id, {module, opts}, {storage, storage_opts}) do
    with {:ok, output} <- module.run(id, read_media(path), opts),
         {:ok, media} <- parse_media(output, path),
         {:ok, upload} <- storage.create_upload(media, storage_opts),
         {:ok, %Output{status: 0}} <- module.run(id, send_media(path, upload), opts),
         :ok <- check_link(upload.link, storage_opts) do
      {:ok, %{"url" => upload.link, "markdown" => write_markdown(media, upload)}}
    else
      {:ok, %Output{text: text}} -> {:error, "The file couldn't be uploaded: #{text}"}
      {:error, message} -> {:error, message}
    end
  end

  defp read_media(path),
    do: %Command{argv: Script.build_argv("media-read", [path]), timeout: @read_timeout}

  defp send_media(path, upload) do
    headers = for {name, value} <- upload.headers, do: "#{name}: #{value}"

    %Command{
      argv: Script.build_argv("media-upload", [path, upload.url | headers]),
      timeout: @upload_timeout
    }
  end

  defp parse_media(%Output{status: 0, text: text}, path) do
    [size, start] = String.split(text, "\n", parts: 2)

    bytes =
      size
      |> String.trim()
      |> String.to_integer()

    with {:ok, start} <- Base.decode64(start, ignore: :whitespace),
         {:ok, type} <- Media.detect_type(start),
         do: limit_size(%Media{name: Path.basename(path), type: type, bytes: bytes}, path),
         else: (:error -> {:error, "#{path} isn't a PNG, JPEG, GIF, WebP, MP4 or WebM file."})
  end

  defp parse_media(%Output{text: text}, _path), do: {:error, text}

  defp limit_size(%Media{bytes: bytes}, path) when bytes > @largest,
    do: {:error, "#{path} has #{bytes} bytes. The most is #{@largest}."}

  defp limit_size(media, _path), do: {:ok, media}

  defp check_link(link, opts) do
    [url: link, method: :head, retry: false]
    |> Keyword.merge(Keyword.get(opts, :req_options, []))
    |> Req.request()
    |> describe_link(link)
  end

  defp describe_link({:ok, %Req.Response{status: 200}}, _link), do: :ok

  defp describe_link({:ok, %Req.Response{status: status}}, link),
    do:
      {:error,
       "The file was uploaded, but #{link} answers #{status}, so others can't open it. The storage isn't open to the public. Tell the person who runs the deployment."}

  defp describe_link({:error, error}, link),
    do:
      {:error,
       "The file was uploaded, but #{link} didn't answer: #{Exception.message(error)} Tell the person who runs the deployment."}

  defp write_markdown(media, upload),
    do: write_embed(media, upload.link) <> write_expiry(upload.expires_at)

  defp write_embed(%Media{type: "image/" <> _kind} = media, link),
    do: "!" <> write_link(media, link)

  defp write_embed(media, link), do: write_link(media, link)

  defp write_expiry(nil), do: ""

  defp write_expiry(time),
    do: "\n\n*Available until #{Calendar.strftime(time, "%B %-d, %Y")}.*"

  defp write_link(media, link), do: "[#{String.replace(media.name, ["[", "]"], "")}](#{link})"
end
