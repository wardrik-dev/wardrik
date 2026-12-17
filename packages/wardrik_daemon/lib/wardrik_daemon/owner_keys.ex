defmodule WardrikDaemon.OwnerKeys do
  @moduledoc """
  Finds the API keys that one owner holds, whoever the agent acts for. It's a `Wardrik.Keys`.

      keys: {WardrikDaemon.OwnerKeys, wardrik: name, owner: "acme"}

  It reads the secret that the owner sealed for `api_key` with the key's name. To look through every
  owner that an agent may use keys from, use `WardrikDaemon.Keys`.

  ## Options

    * `:wardrik` - required. The Wardrik whose vault holds the keys.
    * `:owner` - required. The owner of the keys.
  """

  @behaviour Wardrik.Keys

  alias Wardrik.Keys.Request
  alias Wardrik.Principal

  @impl Wardrik.Keys
  def fetch(%Request{name: name}, opts) do
    owner = Keyword.fetch!(opts, :owner)

    opts
    |> Keyword.fetch!(:wardrik)
    |> Wardrik.Instance.fetch!()
    |> Wardrik.vault()
    |> Wardrik.Vault.fetch(%Principal{id: owner}, name, kind: :api_key)
  end
end
