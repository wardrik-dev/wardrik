defmodule Wardrik.Definitions do
  @moduledoc false

  @prefix "definitions/"

  @doc "Stores `definition` for the agent `id`."
  @spec put(Wardrik.t(), String.t(), map()) :: :ok | {:error, term()}
  def put(wardrik, id, definition) do
    store = definitions_store(wardrik)
    with {:ok, _vsn} <- Wardrik.Store.put(store, @prefix <> id, definition), do: :ok
  end

  @doc "Returns the agent `id`'s definition, or `:error` if it has none."
  @spec fetch(Wardrik.t(), String.t()) :: {:ok, map()} | :error
  def fetch(wardrik, id) do
    store = definitions_store(wardrik)

    case Wardrik.Store.get(store, @prefix <> id) do
      nil -> :error
      definition -> {:ok, definition}
    end
  end

  @doc "Returns the definitions of the agents `ids`, by ID, in one read. Agents without one are left out."
  @spec fetch_many(Wardrik.t(), [String.t()]) :: %{String.t() => map()}
  def fetch_many(wardrik, ids) do
    keys = Enum.map(ids, &(@prefix <> &1))

    wardrik
    |> definitions_store()
    |> Wardrik.Store.lookup_many(keys)
    |> Map.new(fn {@prefix <> id, {definition, _vsn}} -> {id, definition} end)
  end

  @doc "Returns every agent's definition, by ID, in one read."
  @spec all(Wardrik.t()) :: %{String.t() => map()}
  def all(wardrik) do
    wardrik
    |> definitions_store()
    |> Wardrik.Store.entries(@prefix)
    |> Map.new(fn {@prefix <> id, definition, _vsn} -> {id, definition} end)
  end

  @doc "Returns the name of the policy that bounds each agent that has one, by ID, in one read."
  @spec boundaries(Wardrik.t()) :: %{String.t() => String.t() | map()}
  def boundaries(wardrik) do
    wardrik
    |> store()
    |> Wardrik.Store.entries("boundaries/")
    |> Map.new(fn {"boundaries/" <> id, name, _vsn} -> {id, name} end)
  end

  @doc "Removes the agent `id`'s definition and boundary."
  @spec delete(Wardrik.t(), String.t()) :: :ok | {:error, term()}
  def delete(wardrik, id) do
    store = store(wardrik)

    with :ok <- Wardrik.Store.delete(store, @prefix <> id),
         do: Wardrik.Store.delete(store, "boundaries/" <> id)
  end

  @doc "Stores the policy of the scope that defined the agent `id`."
  @spec put_boundary(Wardrik.t(), String.t(), String.t() | map()) :: :ok | {:error, term()}
  def put_boundary(wardrik, id, name) do
    store = store(wardrik)
    with {:ok, _vsn} <- Wardrik.Store.put(store, "boundaries/" <> id, name), do: :ok
  end

  @doc "Returns the name of the policy that bounds the agent `id`, or `nil`."
  @spec boundary(Wardrik.t(), String.t()) :: String.t() | map() | nil
  def boundary(wardrik, id) do
    wardrik
    |> store()
    |> Wardrik.Store.get("boundaries/" <> id)
  end

  @doc "Returns the IDs of the agents with a definition."
  @spec ids(Wardrik.t()) :: [String.t()]
  def ids(wardrik) do
    wardrik
    |> store()
    |> Wardrik.Store.keys(@prefix)
    |> Enum.map(&String.replace_prefix(&1, @prefix, ""))
  end

  defp store(%Wardrik{store: store}), do: Wardrik.Store.scope(store, "wardrik")

  defp definitions_store(%Wardrik{store: store}),
    do: Wardrik.Store.scope(store, "wardrik", format: Wardrik.Definitions.Format)
end
