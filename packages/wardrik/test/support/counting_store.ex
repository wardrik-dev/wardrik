defmodule Wardrik.Test.CountingStore do
  @moduledoc """
  An ETS store that counts the reads of each process, so a test can check that a read takes as many
  for a short log as for a long one.
  """

  @behaviour Wardrik.Store.Adapter

  alias Wardrik.Store.ETS

  @doc "Builds a store over `Wardrik.Store.ETS` named `name`."
  def new(name), do: Wardrik.Store.new(__MODULE__, name)

  @doc "Runs `fun`. Returns how many reads this process made meanwhile."
  def count_reads(fun) do
    Process.put(__MODULE__, 0)
    fun.()
    Process.delete(__MODULE__)
  end

  @doc "Runs `fun`. Returns how many keys this process read meanwhile, each key of a batch counted."
  def count_keys(fun) do
    Process.put({__MODULE__, :keys}, 0)
    fun.()
    Process.delete({__MODULE__, :keys})
  end

  @impl true
  def child_spec(name), do: ETS.child_spec(name)

  @impl true
  def put(name, path, value, opts), do: ETS.put(name, path, value, opts)

  @impl true
  def delete(name, path, opts), do: ETS.delete(name, path, opts)

  @impl true
  def lookup(name, path) do
    count()
    count_keys_read(1)
    ETS.lookup(name, path)
  end

  @impl true
  def keys(name, prefix) do
    count()
    ETS.keys(name, prefix)
  end

  @impl true
  def versions(name, prefix) do
    count()
    ETS.versions(name, prefix)
  end

  @impl true
  def last(name, prefix, opts) do
    count()
    ETS.last(name, prefix, opts)
  end

  @impl true
  def lookup_many(name, paths) do
    count()
    count_keys_read(length(paths))
    for path <- paths, {value, vsn} <- [ETS.lookup(name, path)], do: {path, value, vsn}
  end

  defp count_keys_read(keys) do
    read = Process.get({__MODULE__, :keys}, 0)
    Process.put({__MODULE__, :keys}, read + keys)
  end

  defp count do
    reads = Process.get(__MODULE__, 0)
    Process.put(__MODULE__, reads + 1)
  end
end
