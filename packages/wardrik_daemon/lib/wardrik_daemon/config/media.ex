defmodule WardrikDaemon.Config.Media do
  @moduledoc """
  Reads `config.yaml`'s `media`: where the images and videos agents share from their computers are
  kept. It's one of these:

    * An S3 bucket, such as one on Cloudflare R2. It takes `WardrikComputer.Bucket`'s options.

          media:
            bucket: acme-media
            endpoint: https://<account>.r2.cloudflarestorage.com
            access_key_id: "${MEDIA_ACCESS_KEY_ID}"
            secret_access_key: "${MEDIA_SECRET_ACCESS_KEY}"
            public_url: https://media.acme.com

    * An HTTP service that gives out upload links, so the daemon doesn't hold the bucket's keys. It
      takes `WardrikComputer.MediaService`'s options.

          media:
            url: https://media.acme.com/uploads
            token: "${MEDIA_TOKEN}"
  """

  alias WardrikComputer.Bucket
  alias WardrikComputer.MediaService
  alias WardrikDaemon.Config.Options

  @doc "Returns the `WardrikComputer.Storage` that `section` names, or the key that doesn't read."
  @spec read(map() | nil) :: {:ok, {module(), keyword()} | nil} | {:error, String.t()}
  def read(nil), do: {:ok, nil}
  def read(%{"url" => _url} = section), do: read_storage(section, MediaService)
  def read(section) when map_size(section) > 0, do: read_storage(section, Bucket)
  def read(_empty), do: {:error, "media: is a bucket's keys, or a service's url and token"}

  defp read_storage(section, storage) do
    schema = Options.public(storage.schema(), [:req_options])
    with {:ok, opts} <- Options.validate(section, schema, "media"), do: {:ok, {storage, opts}}
  end
end
