defmodule Wardrik.Store.EKV.Shards do
  @moduledoc """
  Finds how many shards a `Wardrik.Store.EKV` store has when its options don't say.

  [Storage](storage.md) introduces stores.

  EKV divides a store's keys between shards, and each shard has one SQLite database and one
  process that writes to it. The count is fixed when a store is first opened, and nodes refuse a
  peer that has another count. So `fetch_count/1` uses the first of these that has an answer:

    1. The `:shards` option, or the count that this node's files were made with.
    2. The count of a connected node.
    3. 8, when more than half of the cluster's nodes are new and connected, this node included.

  This process answers the other nodes. It holds the node's count, or `:error` while the node is
  new. A node of an earlier version doesn't run this process, so EKV answers for it.

  A new node asks again every 200 ms until one of the last two has an answer, for as long as
  `:wait_for_quorum` lets the store wait. A new node of a cluster that doesn't set
  `:wait_for_quorum` can't wait for the other nodes, so it uses 8.

  A new store has 8 shards, because wardrik 0.1.32 and earlier can't open a store with another
  count, and a person can go back to the previous release. An app that doesn't need that can set
  `:shards` to 4, which answers more. On three nodes with 4 CPUs each and 128 messages at once, 4
  shards answered 337 to 348 replies a second, and 8 shards answered 266 to 283.
  """

  use GenServer, restart: :temporary

  @new 8
  @interval 200
  @call_timeout 5_000

  @doc "Starts the process that answers for the store that `options` start."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: name(options))

  @doc "Returns the count for the store that `options` start, or why no count was found in time."
  @spec fetch_count(keyword()) :: {:ok, pos_integer()} | {:error, :no_quorum}
  def fetch_count(options) do
    with :error <- read_count(options),
         {:ok, count} <- choose(options, options[:cluster_size], options[:wait_for_quorum]) do
      shards = name(options)
      :ok = GenServer.call(shards, {:keep, count})
      {:ok, count}
    end
  end

  defp name(options), do: Module.concat(options[:name], Shards)

  defp choose(options, 1, _wait), do: ask(options, @call_timeout)
  defp choose(options, _size, wait) when is_integer(wait), do: ask(options, wait)
  defp choose(_options, _size, _no_wait), do: {:ok, @new}

  defp ask(options, wait), do: ask_until(options, System.monotonic_time(:millisecond) + wait)

  defp ask_until(options, deadline) do
    answers = ask_nodes(options)

    with :error <- find_count(answers), :error <- count_new(answers, options[:cluster_size]) do
      ask_later(options, deadline)
    end
  end

  defp ask_later(options, deadline) do
    if System.monotonic_time(:millisecond) < deadline do
      Process.sleep(@interval)
      ask_until(options, deadline)
    else
      {:error, :no_quorum}
    end
  end

  defp ask_nodes(options) do
    new =
      :erpc.multicall(
        [node() | Node.list()],
        GenServer,
        :call,
        [name(options), :read],
        @call_timeout
      )

    running = :erpc.multicall(Node.list(), EKV, :info, [options[:name]], @call_timeout)
    new ++ running
  end

  defp find_count(answers), do: Enum.find_value(answers, :error, &read_answer/1)

  defp read_answer({:ok, {:ok, count}}), do: {:ok, count}
  defp read_answer({:ok, %{shards: count}}), do: {:ok, count}
  defp read_answer(_no_count), do: nil

  defp count_new(answers, size) do
    new = Enum.count(answers, &(&1 == {:ok, :error}))
    if new > div(size, 2), do: {:ok, @new}, else: :error
  end

  defp read_count(options) do
    with :error <- Keyword.fetch(options, :shards) do
      options
      |> Keyword.fetch!(:data_dir)
      |> Path.join("shard_0.db")
      |> read_file()
    end
  end

  defp read_file(path), do: if(File.exists?(path), do: read_database(path), else: :error)

  defp read_database(path) do
    {:ok, db} = EKV.Sqlite3.open(path)
    rows = EKV.Sqlite3.fetch_all(db, "SELECT value_int FROM kv_meta WHERE key = 'num_shards'", [])
    :ok = EKV.Sqlite3.close(db)
    read_rows(rows)
  end

  defp read_rows({:ok, [[count]]}), do: {:ok, count}
  defp read_rows(_no_count), do: :error

  @impl GenServer
  def init(options), do: {:ok, read_count(options)}

  @impl GenServer
  def handle_call(:read, _from, count), do: {:reply, count, count}
  def handle_call({:keep, count}, _from, _new), do: {:reply, :ok, {:ok, count}}
end
