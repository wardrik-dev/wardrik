defmodule Wardrik.Store.ETS do
  @moduledoc """
  Keeps keys in memory. They're gone when the store's process stops.

  Application integration fragment. Start the required processes before calling these functions.
  See the [package README](https://hexdocs.pm/wardrik) for complete setup.

      store = Wardrik.Store.ETS.new(name: MyApp.Store)
      children = [{Wardrik.Store, store}]

  Use it for tests, development and data your app can rebuild.
  """

  @behaviour Wardrik.Store.Adapter

  use GenServer

  @doc """
  Builds a store. Starts nothing.

  ## Options

    * `:name` - required. The name of the store's process and table.
  """
  @spec new(keyword()) :: Wardrik.Store.t()
  def new(opts), do: Wardrik.Store.new(__MODULE__, Keyword.fetch!(opts, :name))

  @doc "Starts the store with an empty table, both named `name`."
  @spec start_link(atom()) :: GenServer.on_start()
  def start_link(name) when is_atom(name), do: GenServer.start_link(__MODULE__, name, name: name)

  @impl Wardrik.Store.Adapter
  def child_spec(name), do: %{id: name, start: {__MODULE__, :start_link, [name]}}

  @impl Wardrik.Store.Adapter
  def put(name, path, value, opts),
    do: GenServer.call(name, {:put, path, value, Keyword.fetch(opts, :if_vsn)})

  @impl Wardrik.Store.Adapter
  def lookup(name, path) do
    case :ets.lookup(name, path) do
      [{^path, value, vsn}] -> {value, vsn}
      [] -> nil
    end
  end

  @impl Wardrik.Store.Adapter
  def delete(name, path, opts),
    do: GenServer.call(name, {:delete, path, Keyword.fetch(opts, :if_vsn)})

  @impl Wardrik.Store.Adapter
  def keys(name, prefix) do
    name
    |> first_at_or_after(prefix)
    |> Stream.unfold(fn
      :"$end_of_table" -> nil
      path -> {path, :ets.next(name, path)}
    end)
    |> Enum.take_while(&String.starts_with?(&1, prefix))
  end

  @impl Wardrik.Store.Adapter
  def versions(name, prefix) do
    for path <- keys(name, prefix),
        [{^path, vsn}] <- [:ets.select(name, [{{path, :_, :"$1"}, [], [{{path, :"$1"}}]}])],
        do: {path, vsn}
  end

  @doc """
  Walks the table back from `:before`, or from past the last path under `prefix`, and returns the
  first path it meets with no `/` after `prefix`.
  """
  @impl Wardrik.Store.Adapter
  def last(name, prefix, opts) do
    past = prefix <> <<255>>

    upper =
      opts
      |> Keyword.get(:before, past)
      |> min(past)

    name
    |> :ets.prev(upper)
    |> Stream.unfold(fn
      :"$end_of_table" -> nil
      path -> {path, :ets.prev(name, path)}
    end)
    |> Stream.take_while(&String.starts_with?(&1, prefix))
    |> Enum.find(&direct?(&1, prefix))
  end

  defp direct?(path, prefix) do
    path
    |> binary_part(byte_size(prefix), byte_size(path) - byte_size(prefix))
    |> String.contains?("/")
    |> Kernel.not()
  end

  defp first_at_or_after(name, prefix) do
    if :ets.member(name, prefix), do: prefix, else: :ets.next(name, prefix)
  end

  @impl GenServer
  def init(name),
    do: {:ok, :ets.new(name, [:ordered_set, :protected, :named_table, read_concurrency: true])}

  @impl GenServer
  def handle_call({:put, path, value, if_vsn}, _from, table) do
    if current?(if_vsn, :ets.lookup(table, path)) do
      vsn = System.unique_integer([:positive, :monotonic])
      true = :ets.insert(table, {path, value, vsn})
      {:reply, {:ok, vsn}, table}
    else
      {:reply, {:error, :conflict}, table}
    end
  end

  def handle_call({:delete, path, if_vsn}, _from, table) do
    if deletable?(if_vsn, :ets.lookup(table, path)) do
      true = :ets.delete(table, path)
      {:reply, :ok, table}
    else
      {:reply, {:error, :conflict}, table}
    end
  end

  defp current?(:error, _written), do: true
  defp current?({:ok, nil}, []), do: true
  defp current?({:ok, vsn}, [{_path, _value, vsn}]), do: true
  defp current?({:ok, _vsn}, _written), do: false

  defp deletable?({:ok, _vsn}, []), do: true
  defp deletable?(if_vsn, written), do: current?(if_vsn, written)
end
