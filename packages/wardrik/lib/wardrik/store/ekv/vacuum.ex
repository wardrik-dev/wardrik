defmodule Wardrik.Store.EKV.Vacuum do
  @moduledoc """
  Gives the disk back the space that deleted data leaves in a `Wardrik.Store.EKV` store.

  [Storage](storage.md) introduces stores.

  EKV keeps each shard in one SQLite database. When data is deleted, SQLite keeps its pages in the
  database's file as free pages, and later writes to the same shard use them. The file never
  shrinks on its own, so a store that deleted a lot of data can fill a disk with free pages.

  Every five minutes, this process reads how many free pages each shard has. When the free pages
  take more than the limit and more than a quarter of the file, the process removes them from the
  file, until they take a tenth of the file or half the limit, whichever is larger. The free pages
  that stay let the next writes go on without making the file grow.

  The process removes 500 pages at a time, which is 2 MB. After each step, it runs a checkpoint,
  so the write-ahead log stays small, and then it waits 50 ms. A writer of the shard waits for one
  step at most.

  The process stops working on a shard when a step fails or removes nothing, and tries again five
  minutes later. A step fails when the shard stays locked for more than a second, for example.

  You can't shrink a database this way when it was created without SQLite's incremental vacuum,
  because SQLite then has no record of which pages it can move. EKV turns on incremental vacuum
  when it creates a database.
  """

  use GenServer

  @interval :timer.minutes(5)
  @longest_wait 1_000
  @pause 50
  @step 500

  @enforce_keys [:data_dir, :limit]
  defstruct [:data_dir, :limit]

  @type t() :: %__MODULE__{data_dir: Path.t(), limit: pos_integer()}

  @doc """
  Starts the process for the store that EKV keeps in the vacuum's `:data_dir`. `:limit` is the size
  in bytes that a shard's free pages can always take.
  """
  @spec start_link(t()) :: GenServer.on_start()
  def start_link(%__MODULE__{} = vacuum), do: GenServer.start_link(__MODULE__, vacuum)

  @impl GenServer
  def init(vacuum) do
    schedule()
    {:ok, vacuum}
  end

  @impl GenServer
  def handle_info(:check, vacuum) do
    :ok = shrink_files(vacuum)
    schedule()
    {:noreply, vacuum}
  end

  defp schedule, do: Process.send_after(self(), :check, @interval)

  @doc "Shrinks each shard's file whose free pages take more than the limit and a quarter of the file."
  @spec shrink_files(t()) :: :ok
  def shrink_files(%__MODULE__{} = vacuum) do
    vacuum.data_dir
    |> Path.join("shard_*.db")
    |> Path.wildcard()
    |> Enum.each(&shrink_file(&1, vacuum.limit))
  end

  defp shrink_file(path, limit) do
    path
    |> EKV.Sqlite3.open()
    |> shrink_database(limit)
  end

  defp shrink_database({:ok, db}, limit) do
    :ok = EKV.Sqlite3.execute(db, "PRAGMA busy_timeout=#{@longest_wait}")
    :ok = EKV.Sqlite3.execute(db, "PRAGMA synchronous=NORMAL")
    :ok = EKV.Sqlite3.execute(db, "PRAGMA wal_autocheckpoint=0")
    limit_pages = div(limit, read_number(db, "page_size"))
    pages = read_number(db, "page_count")
    free = read_number(db, "freelist_count")

    if free > max(limit_pages, div(pages, 4)),
      do: remove_pages(db, free, max(div(limit_pages, 2), div(pages - free, 9)))

    EKV.Sqlite3.close(db)
  end

  defp shrink_database({:error, _reason}, _limit), do: :ok

  defp remove_pages(db, free, kept) when free > kept do
    _result =
      EKV.Sqlite3.execute(db, "PRAGMA incremental_vacuum(#{min(@step, free - kept)})")

    _copied = EKV.Sqlite3.fetch_all(db, "PRAGMA wal_checkpoint(PASSIVE)", [])
    Process.sleep(@pause)
    left = read_number(db, "freelist_count")
    if left < free, do: remove_pages(db, left, kept), else: :ok
  end

  defp remove_pages(_db, _free, _kept), do: :ok

  defp read_number(db, pragma) do
    {:ok, [[number]]} = EKV.Sqlite3.fetch_all(db, "PRAGMA #{pragma}", [])
    number
  end
end
