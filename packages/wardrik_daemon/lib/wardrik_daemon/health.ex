defmodule WardrikDaemon.Health do
  @moduledoc """
  Runs the checks of `WardrikDaemon.Doctor` in the running daemon, and lists the secrets that the
  deployment needs and doesn't have.

      health = %WardrikDaemon.Health{dirs: dirs, env: env}
      %{"checks" => _checks, "missing" => _secrets} = WardrikDaemon.Health.check(health, scope)

  The daemon can open its vault, so it knows which secrets are saved. `wardrik doctor` doesn't.
  """

  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Doctor
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.RequiredSecrets

  @enforce_keys [:dirs, :env]
  defstruct @enforce_keys

  @typedoc "The daemon's directories, and the environment it started with."
  @type t() :: %__MODULE__{dirs: Dirs.t(), env: %{String.t() => String.t()}}

  @doc """
  Returns the `"checks"`, and the `"missing"` secrets. A person who can't list the deployment's
  secrets gets no missing ones.
  """
  @spec check(t(), Wardrik.Scope.t()) :: map()
  def check(%__MODULE__{env: env} = health, scope) do
    {held, missing} = list_secrets(health, scope)

    checks =
      env
      |> Doctor.run(held: held)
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

  defp list_secrets(health, scope) do
    case list_held(health, scope) do
      {:ok, held} -> {held, RequiredSecrets.list_missing(health.dirs, held)}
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
