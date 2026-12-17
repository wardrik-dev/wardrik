defmodule WardrikDaemon.DeploymentKeys do
  @moduledoc """
  Finds the keys that the deployment holds, for services that start before Wardrik does. It's a
  `Wardrik.Keys`.

      {WardrikComputer.MediaService, [url: url] ++ WardrikDaemon.DeploymentKeys.build_options(vault)}

  It reads the deployment's secret with the key's name on every call, so a new value works at once. It
  gives keys to the deployment only. Anyone else, or no one, gets `{:error, :not_found}`. To find the
  keys that an agent may use, use `WardrikDaemon.Keys`.

  ## Options

    * `:vault` - required. The deployment's secrets, as `t:WardrikDaemon.Config.vault/0`.
  """

  @behaviour Wardrik.Keys

  alias Wardrik.Keys.Request
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias WardrikDaemon.Config

  @doc "Returns the `:keys` and `:principal` options of a service that uses the deployment's keys."
  @spec build_options(Config.vault()) :: [keys: {module(), keyword()}, principal: Principal.t()]
  def build_options(vault) do
    deployment = Owned.deployment()
    [keys: {__MODULE__, vault: vault}, principal: %Principal{id: deployment}]
  end

  @impl Wardrik.Keys
  def fetch(%Request{name: name, principal: principal}, opts) do
    vault = Keyword.fetch!(opts, :vault)
    deployment = Owned.deployment()

    with %Principal{id: ^deployment} <- principal,
         {:ok, key} <- vault.(name) do
      {:ok, key}
    else
      _other -> {:error, :not_found}
    end
  end
end
