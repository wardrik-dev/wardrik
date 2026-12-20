defmodule WardrikDaemon.Health do
  @moduledoc """
  Runs the checks of `WardrikDaemon.Doctor` in the running daemon, and lists the secrets that the
  deployment needs and doesn't have.

      health = %WardrikDaemon.Health{wardrik: name, dirs: dirs, env: env, store: store, vault: vault}
      %{"checks" => _checks, "missing" => _secrets} = WardrikDaemon.Health.check(health, scope)

  The daemon can open its vault and its store, so it knows which secrets and settings are saved, and
  which notify targets, MCP servers, channels, computers and APIs people saved for the agent files to
  name. `wardrik doctor` doesn't.
  """

  alias WardrikDaemon.Config
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Doctor
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.RequiredSecrets
  alias WardrikDaemon.SavedConfig

  @enforce_keys [:wardrik, :dirs, :env, :store, :vault]
  defstruct @enforce_keys

  @typedoc """
  The running Wardrik's name, the daemon's directories, the environment it started with, the store
  it keeps its settings in, and the deployment's secrets.
  """
  @type t() :: %__MODULE__{
          wardrik: atom(),
          dirs: Dirs.t(),
          env: %{String.t() => String.t()},
          store: Wardrik.Store.t(),
          vault: Config.vault()
        }

  @doc """
  Returns the `"checks"`, and the `"missing"` secrets. A person who can't list the deployment's
  secrets gets no missing ones.
  """
  @spec check(t(), Wardrik.Scope.t()) :: map()
  def check(%__MODULE__{env: env} = health, scope) do
    saved = SavedConfig.read(health.store)
    {held, missing} = list_secrets(health, scope, saved)

    checks =
      env
      |> Doctor.run(held: held, saved: saved, vault: health.vault, wardrik: health.wardrik)
      |> Enum.map(&encode_check/1)

    %{"checks" => checks, "missing" => Enum.map(missing, &encode_secret/1)}
  end

  @doc """
  Returns the names of the deployment's secrets, and of the variables that the daemon's environment
  sets. Returns an error to a person who can't list the deployment's secrets.
  """
  @spec list_held(t(), Wardrik.Scope.t()) :: {:ok, [String.t()]} | {:error, Wardrik.Error.t()}
  def list_held(%__MODULE__{dirs: dirs, env: env}, scope) do
    with {:ok, %{"secrets" => secrets}} <-
           Wardrik.run(scope, "secrets.list", %{"owner" => "deployment"}) do
      set = EnvFile.load(dirs.env_file, env)
      {:ok, Enum.map(secrets, & &1["name"]) ++ Map.keys(set)}
    end
  end

  defp list_secrets(health, scope, saved) do
    case list_held(health, scope) do
      {:ok, held} -> {held, RequiredSecrets.list_missing(health.dirs, held, saved: saved)}
      {:error, _hidden} -> {[], []}
    end
  end

  defp encode_check({status, name, found}),
    do: %{"status" => Atom.to_string(status), "name" => name, "found" => to_string(found)}

  defp encode_secret(secret) do
    encoded = %{
      "name" => secret.name,
      "purpose" => secret.purpose,
      "uses" => secret.uses,
      "ask" => secret.ask,
      "restart" => RequiredSecrets.read_at_start?(secret)
    }

    if secret.link, do: Map.put(encoded, "link", secret.link), else: encoded
  end
end
