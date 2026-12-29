defmodule WardrikDaemon.Config.Services do
  @moduledoc """
  Reads `config.yaml`'s `services`: the HTTP services that do a job for every agent of the deployment,
  by the name of the job.

      services:
        search:
          url: https://search.acme.example
          key: SEARCH_TOKEN

    * `search` - answers `web_search`. See `WardrikDaemon.SearchService`.

  Each service takes `url`, and `key`, the name of the deployment's secret that holds the service's
  bearer token, sealed `--for api_key`. The daemon reads the secret on every call, so a new token works
  at once.

  People can also save `services` while the daemon runs. See `WardrikDaemon.ConfigEditor`.
  """

  alias WardrikDaemon.Config.Options

  @service [
    url: [type: :string, required: true],
    key: [type: :string, required: true]
  ]

  @enforce_keys [:url, :key]
  defstruct @enforce_keys

  @typedoc "A service's address, and the name of the secret that holds its token."
  @type t() :: %__MODULE__{url: String.t(), key: String.t()}

  @doc "Returns the services by name, or the key that doesn't read."
  @spec read(keyword(map())) :: {:ok, %{atom() => t()}} | {:error, String.t()}
  def read(section) do
    with {:ok, services} <- Options.each(section, &read_service/2), do: {:ok, Map.new(services)}
  end

  defp read_service(name, yaml) do
    path = "services.#{name}"

    with {:ok, opts} <- Options.validate(yaml, @service, path),
         :ok <- check_url(URI.new(opts[:url]), path),
         do: {:ok, struct!(__MODULE__, opts)}
  end

  defp check_url({:ok, %URI{scheme: scheme, host: host}}, _path)
       when scheme in ["http", "https"] and host not in [nil, ""],
       do: :ok

  defp check_url(_url, path), do: {:error, "#{path}.url: is an http or https URL"}
end
