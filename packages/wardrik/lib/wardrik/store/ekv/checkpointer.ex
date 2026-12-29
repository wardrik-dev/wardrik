defmodule Wardrik.Store.EKV.Checkpointer do
  @moduledoc """
  Limits how large the write-ahead logs of a `Wardrik.Store.EKV` store grow.

  [Storage](storage.md) introduces stores.

  EKV keeps each shard in one SQLite database. SQLite adds every write to the database's
  write-ahead log, and a checkpoint copies the log into the database. EKV checkpoints each shard
  about once a second, without making writers wait. SQLite starts a log again from its beginning
  only when a checkpoint has copied all of it. While a shard takes writes all the time, each
  checkpoint ends with new writes in the log, so the log grows for as long as the writes last.

  Every half second, this process looks at the size of each shard's log. When a log is larger than
  the limit, the process runs two checkpoints on that shard:

    1. The first copies most of the log while writers carry on.
    2. The second makes the shard's writers wait while it copies what is left. The next write
       then starts the log from its beginning.

  A disk that is slower than the writes therefore slows the writes down, and doesn't fill up with
  logs.

  The second checkpoint waits up to a second for reads that still use the log. SQLite runs one
  checkpoint of a database at a time, and refuses another one at once, so the process asks again
  every 20 ms for up to a second while EKV's own checkpoint runs. If the log still can't start
  again, the process tries again half a second later.
  """

  use GenServer

  @interval 500
  @longest_wait 1_000
  @retry_interval 20

  @enforce_keys [:data_dir, :limit]
  defstruct [:data_dir, :limit]

  @type t() :: %__MODULE__{data_dir: Path.t(), limit: pos_integer()}

  @doc """
  Starts the process for the store that EKV keeps in the checkpointer's `:data_dir`. `:limit` is
  the size in bytes above which a shard's log starts again.
  """
  @spec start_link(t()) :: GenServer.on_start()
  def start_link(%__MODULE__{} = checkpointer),
    do: GenServer.start_link(__MODULE__, checkpointer)

  @impl GenServer
  def init(checkpointer) do
    schedule()
    {:ok, checkpointer}
  end

  @impl GenServer
  def handle_info(:check, checkpointer) do
    :ok = restart_logs(checkpointer)
    schedule()
    {:noreply, checkpointer}
  end

  defp schedule, do: Process.send_after(self(), :check, @interval)

  @doc "Starts again each log that is larger than the limit."
  @spec restart_logs(t()) :: :ok
  def restart_logs(%__MODULE__{} = checkpointer) do
    checkpointer.data_dir
    |> Path.join("shard_*.db-wal")
    |> Path.wildcard()
    |> Enum.filter(&larger?(&1, checkpointer.limit))
    |> Enum.each(&restart_log/1)
  end

  defp larger?(log, limit) do
    case File.stat(log) do
      {:ok, %{size: size}} -> size > limit
      {:error, _reason} -> false
    end
  end

  defp restart_log(log) do
    log
    |> String.replace_suffix("-wal", "")
    |> EKV.Sqlite3.open()
    |> checkpoint()
  end

  defp checkpoint({:ok, db}) do
    :ok = EKV.Sqlite3.execute(db, "PRAGMA busy_timeout=#{@longest_wait}")
    _copied = EKV.Sqlite3.fetch_all(db, "PRAGMA wal_checkpoint(PASSIVE)", [])
    :ok = restart_until(db, System.monotonic_time(:millisecond) + @longest_wait)
    EKV.Sqlite3.close(db)
  end

  defp checkpoint({:error, _reason}), do: :ok

  defp restart_until(db, deadline) do
    result = EKV.Sqlite3.fetch_all(db, "PRAGMA wal_checkpoint(RESTART)", [])

    if refused?(result) and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(@retry_interval)
      restart_until(db, deadline)
    else
      :ok
    end
  end

  defp refused?(result), do: match?({:ok, [[1, _log, _copied]]}, result)
end
