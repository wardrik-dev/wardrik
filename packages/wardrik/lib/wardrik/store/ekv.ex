defmodule Wardrik.Store.EKV do
  @moduledoc """
  Keeps keys on disk with EKV, copied to each connected node.

  It's a `Wardrik.Store.Adapter`. [Storage](storage.md) compares it with the others.

      store = Wardrik.Store.EKV.new(name: :my_app, data_dir: "/var/lib/my_app")
      children = [{Wardrik.Store, store}]

  Keys sit under `wardrik_store/`, so the store can share an EKV instance with other data.

  `lookup/2` reads this node's copy, which can lag behind another node's write.
  `lookup_consistent/2` asks a majority of the nodes for the key first, and then reads the copy
  that the answer brought up to date. EKV raises when too few nodes answer, and
  `lookup_consistent/2` returns that failure as `{:error, reason}`.

  EKV refuses an unconditional write or delete over a key once it's written with `:if_vsn`.
  This adapter then reads the key's version and writes over that, so a key takes both kinds
  of writes.
  """

  @behaviour Wardrik.Store.Adapter

  alias Wardrik.Store.EKV.Checkpointer
  alias Wardrik.Store.EKV.Shards
  alias Wardrik.Store.EKV.Vacuum

  @root "wardrik_store/"
  @wal_size_limit 64 * 1024 * 1024
  @free_size_limit 16 * 1024 * 1024

  @doc """
  Builds a store. Starts nothing.

  ## Options

    * `:name` - required. The EKV instance's name.
    * `:data_dir` - required. The directory that EKV keeps its files in.
    * `:cluster_size` - `1` unless set.
    * `:shards` - how many databases EKV divides the keys between. `Wardrik.Store.EKV.Shards` finds
      the count unless set, and a new store has 8.
    * `:wal_size_limit` - the size in bytes above which `Wardrik.Store.EKV.Checkpointer` starts a
      shard's write-ahead log again, 64 MB unless set.

  Other options are passed to EKV when the store starts.
  """
  @spec new(keyword()) :: Wardrik.Store.t()
  def new(opts) do
    options = Keyword.put_new(opts, :cluster_size, 1)
    Wardrik.Store.new(__MODULE__, %{name: Keyword.fetch!(opts, :name), options: options})
  end

  @impl Wardrik.Store.Adapter
  def child_spec(%{name: name, options: options}) do
    data_dir = Keyword.fetch!(options, :data_dir)

    checkpointer = %Checkpointer{
      data_dir: data_dir,
      limit: Keyword.get(options, :wal_size_limit, @wal_size_limit)
    }

    vacuum = %Vacuum{data_dir: data_dir, limit: @free_size_limit}

    ekv = Supervisor.child_spec({EKV, options}, start: {__MODULE__, :start_link, [options]})
    checkpointers = supervise(Checkpointer, [{Checkpointer, checkpointer}], [])
    vacuums = supervise(Vacuum, [{Vacuum, vacuum}], [])
    children = [{Shards, options}, ekv, checkpointers, vacuums]

    supervise(name, children, name: Module.concat(name, Disk))
  end

  @doc false
  @spec start_link(keyword()) :: Supervisor.on_start() | {:error, :no_quorum}
  def start_link(options) do
    with {:ok, shards} <- Shards.fetch_count(options) do
      options
      |> Keyword.put(:shards, shards)
      |> EKV.start_link()
    end
  end

  defp supervise(id, children, opts) do
    options = [strategy: :rest_for_one] ++ opts

    Supervisor.child_spec(
      %{id: id, start: {Supervisor, :start_link, [children, options]}},
      type: :supervisor
    )
  end

  @impl Wardrik.Store.Adapter
  def put(%{name: name} = config, path, value, opts) do
    case EKV.put(name, @root <> path, value, conditional(opts)) do
      :ok -> {:ok, nil}
      {:ok, vsn} -> {:ok, vsn}
      {:error, :cas_managed_key} -> over(config, path, &put(config, path, value, if_vsn: &1))
      {:error, reason} -> {:error, reason}
    end
  end

  @impl Wardrik.Store.Adapter
  def lookup(%{name: name}, path), do: EKV.lookup(name, @root <> path)

  @impl Wardrik.Store.Adapter
  def lookup_consistent(%{name: name} = config, path) do
    _value = EKV.get(name, @root <> path, consistent: true)
    {:ok, lookup(config, path)}
  rescue
    error in RuntimeError -> {:error, {:consistent_read_failed, Exception.message(error)}}
  catch
    :exit, {:timeout, _call} -> {:error, :timeout}
  end

  @impl Wardrik.Store.Adapter
  def delete(%{name: name} = config, path, opts) do
    case EKV.delete(name, @root <> path, conditional(opts)) do
      :ok -> :ok
      {:ok, _vsn} -> :ok
      {:error, :not_found} -> :ok
      {:error, :cas_managed_key} -> over(config, path, &delete(config, path, if_vsn: &1))
      {:error, reason} -> {:error, reason}
    end
  end

  # An unconditional write over a key EKV manages by version: over the version read, again
  # if another write lands between the read and this one.
  defp over(config, path, write) do
    vsn =
      case lookup(config, path) do
        {_value, vsn} -> vsn
        nil -> nil
      end

    case write.(vsn) do
      {:error, :conflict} -> over(config, path, write)
      written -> written
    end
  end

  @impl Wardrik.Store.Adapter
  def keys(%{name: name}, prefix) do
    name
    |> EKV.keys(@root <> prefix)
    |> Enum.map(fn {key, _vsn} -> String.replace_prefix(key, @root, "") end)
  end

  @impl Wardrik.Store.Adapter
  def versions(%{name: name}, prefix) do
    for {key, vsn} <- EKV.keys(name, @root <> prefix),
        do: {String.replace_prefix(key, @root, ""), vsn}
  end

  defp conditional(opts) do
    case Keyword.fetch(opts, :if_vsn) do
      {:ok, vsn} -> [if_vsn: vsn, resolve_unconfirmed: true]
      :error -> []
    end
  end
end
