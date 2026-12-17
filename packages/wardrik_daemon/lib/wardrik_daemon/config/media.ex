defmodule WardrikDaemon.Config.Media do
  @moduledoc """
  Reads `config.yaml`'s `media`: where the images and videos agents share from their computers are
  kept. It's one of these:

    * An S3 bucket, such as one on Cloudflare R2. It takes `WardrikComputer.Bucket`'s options.

          media:
            bucket: acme-media
            endpoint: https://<account>.r2.cloudflarestorage.com
            public_url: https://media.acme.com

    * An HTTP service that gives out upload links, so the daemon doesn't hold the bucket's keys. It
      takes `WardrikComputer.MediaService`'s options.

          media:
            url: https://media.acme.com/uploads

  The bucket's `access_key_id` and `secret_access_key`, and the service's `token`, can be set here too.
  Without them, the daemon reads the deployment's secrets `MEDIA_ACCESS_KEY_ID`,
  `MEDIA_SECRET_ACCESS_KEY` and `MEDIA_TOKEN`, sealed `--for api_key`, each time an agent shares a
  file.

  People can also save `media` while the daemon runs, without any keys in it. See
  `WardrikDaemon.ConfigEditor`.
  """

  alias WardrikComputer.Bucket
  alias WardrikComputer.MediaService
  alias WardrikDaemon.Config.Options

  @doc "Returns the `WardrikComputer.Storage` that `section` names, or the key that doesn't read."
  @spec read(map() | nil) :: {:ok, {module(), keyword()} | nil} | {:error, String.t()}
  def read(nil), do: {:ok, nil}
  def read(%{"url" => _url} = section), do: read_storage(section, MediaService)
  def read(section) when map_size(section) > 0, do: read_storage(section, Bucket)
  def read(_empty), do: {:error, "media: is a bucket's keys, or a service's url"}

  @doc "Returns the names of the deployment's secrets that the storage needs, because its options don't hold them."
  @spec list_secrets({module(), keyword()} | nil) :: [String.t()]
  def list_secrets(nil), do: []

  def list_secrets({storage, opts}) do
    for key <- storage.keys(),
        not Keyword.has_key?(opts, key.option),
        do: key.name
  end

  defp read_storage(section, storage) do
    schema = Options.public(storage.schema(), [:keys, :principal, :req_options])
    with {:ok, opts} <- Options.validate(section, schema, "media"), do: {:ok, {storage, opts}}
  end
end
