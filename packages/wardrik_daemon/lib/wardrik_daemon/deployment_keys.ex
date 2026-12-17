defmodule WardrikDaemon.DeploymentKeys do
  @moduledoc """
  Finds the keys that the deployment holds, for services that start before Wardrik does. It's a
  `Wardrik.Keys`.

      keys: {WardrikDaemon.DeploymentKeys, vault: vault}

  It reads the deployment's secret with the key's name on every call, so a new value works at once.
  To find the keys that an agent may use, use `WardrikDaemon.Keys`.

  ## Options

    * `:vault` - required. The deployment's secrets, as `t:WardrikDaemon.Config.vault/0`.
  """

  @behaviour Wardrik.Keys

  alias Wardrik.Keys.Request

  @impl Wardrik.Keys
  def fetch(%Request{name: name}, opts) do
    vault = Keyword.fetch!(opts, :vault)
    with :error <- vault.(name), do: {:error, :not_found}
  end
end
