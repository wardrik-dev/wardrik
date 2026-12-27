defmodule WardrikDaemon.Dump do
  @moduledoc """
  Copies everything the daemon keeps to a file, and back into an empty store. `wardrik dump`,
  `wardrik restore` and `GET /v1/dump` use it.

      lines = WardrikDaemon.Dump.read(store)
      {:ok, count} = WardrikDaemon.Dump.write(other, File.stream!("wardrik.dump"))

    * `read/1` works while the daemon runs and while it's stopped. See `Wardrik.Store.Dump`.
    * `write/2` needs an empty store, with the daemon stopped.
    * The store that `write/2` fills can be another kind, so the two move a deployment between disk,
      Postgres and S3.
    * A dump names the release that took it. An earlier release refuses it, because it might not
      read what a later one keeps.
    * Secrets stay sealed with the vault's key, which a dump doesn't hold.

  `with_store/2` opens the store of a daemon that's stopped.
  """

  alias Wardrik.Store
  alias WardrikDaemon.Cluster
  alias WardrikDaemon.Config
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.Server

  @doc "Returns a stream of the lines of a dump of `store`."
  @spec read(Store.t()) :: Enumerable.t()
  def read(store), do: Store.Dump.read(store, about: %{"release" => release()})

  @doc "Writes the dump in `lines` to `store`, which must be empty. Returns how many keys it holds."
  @spec write(Store.t(), Enumerable.t()) ::
          {:ok, non_neg_integer()} | {:error, String.t()}
  def write(store, lines) do
    with {:ok, about} <- Store.Dump.check(lines),
         :ok <- check_release(about),
         do: Store.Dump.write(store, lines)
  end

  @doc """
  Opens the store that `config.yaml` and `env`, the environment, name, calls `run` with it, and
  closes it. Returns what `run` returns. Use it only while the daemon is stopped.
  """
  @spec with_store(%{String.t() => String.t()}, (Store.t() -> result)) ::
          result | {:error, String.t()}
        when result: term()
  def with_store(env, run) do
    dirs = Dirs.new(env)
    env = EnvFile.load(dirs.env_file, env)

    with {:ok, boot} <- Config.bootstrap(dirs, env),
         :ok <- check_cluster(boot) do
      boot.storage
      |> Server.build_store(nil, __MODULE__, dirs)
      |> open(run)
    end
  end

  defp open(store, run) do
    {:ok, _started} = Application.ensure_all_started([:ekv, :ecto_sql, :postgrex])

    # The CLI runs in a VM of its own that ends with the command, so no tree holds the store.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    case Supervisor.start_link([{Store, store}], strategy: :one_for_one) do
      {:ok, supervisor} ->
        result = run.(store)
        :ok = Supervisor.stop(supervisor)
        result

      {:error, reason} ->
        {:error, "The store didn't open: #{Exception.format_exit(reason)}"}
    end
  end

  defp check_cluster(%{storage: nil, cluster: %Cluster{}}),
    do:
      {:error,
       "Every write to the cluster's store needs a majority of its nodes, so one node can't open the store alone. Start the cluster, then run dump. To restore, remove cluster from config.yaml, or use Postgres or S3."}

  defp check_cluster(_boot), do: :ok

  defp check_release(%{"release" => release}) do
    if Version.compare(release, release()) == :gt,
      do:
        {:error,
         "The dump is from release #{release}, and this is #{release()}. Upgrade to #{release} first."},
      else: :ok
  end

  defp check_release(_about), do: :ok

  defp release do
    :wardrik_daemon
    |> Application.spec(:vsn)
    |> to_string()
  end
end
