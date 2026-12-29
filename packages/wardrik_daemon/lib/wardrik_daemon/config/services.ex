defmodule WardrikDaemon.Config.Services do
  @moduledoc """
  Reads `config.yaml`'s `services`: the HTTP services that answer tools for every agent of the
  deployment, by the name of the tool.

      services:
        web_search:
          url: https://search.acme.example
          bearer_token: SEARCH_TOKEN

    * `web_search` - searches the web. See `WardrikDaemon.SearchService`.

  Each service takes `url`, and `bearer_token`, the name of the deployment's secret that holds the
  service's bearer token, sealed `--for api_key`. The name has only capital letters, digits and
  underscores, so that a token pasted in its place is refused and never saved. The daemon reads the
  secret on every call, so a new token works at once.

  People can also save `services` while the daemon runs. See `WardrikDaemon.ConfigEditor`.
  """

  alias WardrikDaemon.Config.Options

  @service [
    url: [type: :string, required: true],
    bearer_token: [type: :string, required: true]
  ]

  @secret_name ~r/\A[A-Z][A-Z0-9_]*\z/

  @enforce_keys [:url, :bearer_token]
  defstruct @enforce_keys

  @typedoc "A service's address, and the name of the secret that holds its token."
  @type t() :: %__MODULE__{url: String.t(), bearer_token: String.t()}

  @doc "Returns the services by name, or the key that doesn't read."
  @spec read(keyword(map())) :: {:ok, %{atom() => t()}} | {:error, String.t()}
  def read(section) do
    with {:ok, services} <- Options.each(section, &read_service/2), do: {:ok, Map.new(services)}
  end

  defp read_service(name, yaml) do
    path = "services.#{name}"

    with {:ok, opts} <- Options.validate(yaml, @service, path),
         :ok <- check_url(URI.new(opts[:url]), path),
         :ok <- check_secret_name(opts[:bearer_token], path),
         do: {:ok, struct!(__MODULE__, opts)}
  end

  defp check_url({:ok, %URI{scheme: scheme, host: host}}, _path)
       when scheme in ["http", "https"] and host not in [nil, ""],
       do: :ok

  defp check_url(_url, path), do: {:error, "#{path}.url: is an http or https URL"}

  defp check_secret_name(name, path) do
    if Regex.match?(@secret_name, name),
      do: :ok,
      else:
        {:error,
         "#{path}.bearer_token: is the name of a secret, such as SEARCH_TOKEN, and not the token. " <>
           "Seal the token with wardrik vault put SEARCH_TOKEN --for api_key"}
  end
end
