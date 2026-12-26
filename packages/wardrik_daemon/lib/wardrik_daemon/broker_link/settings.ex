defmodule WardrikDaemon.BrokerLink.Settings do
  @moduledoc """
  The settings that a broker gives when a person approves a link: where the deployment asks for
  credentials, the secret that signs requests in both directions, and the names and globs of the
  credentials that the broker answers. `config.yaml`'s `broker` takes them.
  """

  @enforce_keys [:url, :secret, :credentials]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{url: String.t(), secret: String.t(), credentials: [String.t()]}

  @doc "Reads the settings from the broker's answer to an approved link."
  @spec read(map()) :: {:ok, t()} | {:error, String.t()}
  def read(%{"broker" => %{"url" => url, "secret" => secret, "credentials" => [_ | _] = names}})
      when is_binary(url) and is_binary(secret) do
    if Enum.all?(names, &is_binary/1),
      do: {:ok, %__MODULE__{url: url, secret: secret, credentials: names}},
      else: refuse()
  end

  def read(_answer), do: refuse()

  defp refuse,
    do:
      {:error,
       "The broker approved the link, but its answer has no broker url, secret and credentials."}
end
