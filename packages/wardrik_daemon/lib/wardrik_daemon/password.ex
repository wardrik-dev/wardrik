defmodule WardrikDaemon.Password do
  @moduledoc """
  The admin's password, which the HTTP API takes in place of a token.

      WARDRIK_PASSWORD=... wardrik serve
      curl http://admin:...@127.0.0.1:4747/v1/agents

    * `WARDRIK_PASSWORD` sets the password when the daemon starts and the store has none.
      `WARDRIK_PASSWORD_FILE` names a file to read the password from, such as a Docker secret.
    * Once the store has a password, both variables are ignored, also after a restart. Change the
      password with `wardrik password`, or with `PUT /v1/password`.
    * A request with the password acts as `user:admin`. See `WardrikDaemon.Authenticator`.
    * Without a password, only tokens work. See `WardrikDaemon.Tokens`.
    * The store keeps a salted PBKDF2 hash, never the password.
  """

  @behaviour Wardrik.Format

  @iterations 10_000
  @key "admin"

  @typedoc "What the store keeps of a password."
  @type kept() :: %{salt: binary(), iterations: pos_integer(), hash: binary()}

  @doc "Returns a child spec that sets the first password, with `:store` and `:password`."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}

  @doc "Sets the first password while its supervisor starts, then leaves nothing running."
  @spec start_link(keyword()) :: :ignore
  def start_link(opts) do
    %{store: store, password: password} = Map.new(opts)
    :ok = set_first(store, password)
    :ignore
  end

  @doc """
  Returns the password that `env`, a map of environment variables, gives: `[password]`, or `[]` if
  it gives none. An empty variable gives none.
  """
  @spec read_env(%{String.t() => String.t()}) :: {:ok, [String.t()]} | {:error, String.t()}
  def read_env(env) do
    case {read_variable(env, "WARDRIK_PASSWORD"), read_variable(env, "WARDRIK_PASSWORD_FILE")} do
      {[], []} ->
        {:ok, []}

      {[password], []} ->
        check_env(password, "WARDRIK_PASSWORD")

      {[], [path]} ->
        read_file(path)

      {[_password], [_path]} ->
        {:error, "Set WARDRIK_PASSWORD or WARDRIK_PASSWORD_FILE, not both."}
    end
  end

  @doc "Sets the password, unless `store` has one."
  @spec set_first(Wardrik.Store.t(), String.t()) :: :ok
  def set_first(store, password) do
    kept = passwords(store)
    hashed = hash_password(password)

    case Wardrik.Store.put(kept, @key, hashed, if_vsn: nil) do
      {:ok, _vsn} -> :ok
      {:error, :conflict} -> :ok
    end
  end

  @doc "Sets the password in place of the last one, which stops working at once."
  @spec set(Wardrik.Store.t(), String.t()) :: :ok | {:error, String.t()}
  def set(store, password) do
    with :ok <- check(password) do
      kept = passwords(store)
      hashed = hash_password(password)
      {:ok, _vsn} = Wardrik.Store.put(kept, @key, hashed)
      :ok
    end
  end

  @doc "Returns whether `password` is the admin's. A token never is, so a wrong token costs no hash."
  @spec valid?(Wardrik.Store.t(), String.t()) :: boolean()
  def valid?(_store, "wdk_" <> _token), do: false

  def valid?(store, password) do
    kept = passwords(store)

    case Wardrik.Store.get(kept, @key) do
      nil -> false
      hashed -> matches?(hashed, password)
    end
  end

  defp matches?(kept, password) do
    password
    |> derive(kept.salt, kept.iterations)
    |> Plug.Crypto.secure_compare(kept.hash)
  end

  defp read_variable(env, name), do: for({^name, value} when value != "" <- env, do: value)

  defp read_file(path) do
    case File.read(path) do
      {:ok, text} ->
        text
        |> String.trim_trailing()
        |> check_env("WARDRIK_PASSWORD_FILE")

      {:error, reason} ->
        {:error, "WARDRIK_PASSWORD_FILE: #{path} can't be read: #{:file.format_error(reason)}."}
    end
  end

  defp check_env(password, name) do
    case check(password) do
      :ok -> {:ok, [password]}
      {:error, why} -> {:error, "#{name}: #{why}"}
    end
  end

  defp check(""), do: {:error, "The password is empty."}

  defp check("wdk_" <> _token),
    do: {:error, "A password can't start with wdk_, because tokens start with it."}

  defp check(_password), do: :ok

  defp hash_password(password) do
    salt = :crypto.strong_rand_bytes(16)
    %{salt: salt, iterations: @iterations, hash: derive(password, salt, @iterations)}
  end

  defp derive(password, salt, iterations),
    do: :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, 32)

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%{salt: salt, iterations: iterations, hash: hash}) do
    %{
      "salt" => Base.encode64(salt),
      "iterations" => iterations,
      "hash" => Base.encode64(hash)
    }
  end

  @impl Wardrik.Format
  def load(1, %{"salt" => salt, "iterations" => iterations, "hash" => hash}) do
    with {:ok, salt} <- Base.decode64(salt),
         {:ok, hash} <- Base.decode64(hash) do
      {:ok, %{salt: salt, iterations: iterations, hash: hash}}
    else
      :error -> {:error, "its salt or hash isn't readable"}
    end
  end

  defp passwords(store), do: Wardrik.Store.scope(store, "passwords", format: __MODULE__)
end
