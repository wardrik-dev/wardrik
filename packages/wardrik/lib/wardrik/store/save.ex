defmodule Wardrik.Store.Save do
  @moduledoc """
  A value to write together with the entries that belong to it. `Wardrik.Store.save/3` writes it.

  [Storage](storage.md) introduces stores.

      pages = Wardrik.Store.scope(store, "pages")

      store
      |> Wardrik.Store.Save.new("agt_1", %{"pages" => ["b", "c"]})
      |> Wardrik.Store.Save.add(pages, %{"agt_1/c" => [3, 4]})
      |> Wardrik.Store.Save.remove(pages, ["agt_1/a"])

  The struct holds full paths and JSON text, which is what `c:Wardrik.Store.Adapter.save/3` takes.

    * `:path` and `:value` - the value and where it's written.
    * `:added` - `{path, value}` for each entry to write where nothing is written yet.
    * `:removed` - the paths to remove. No path is both added and removed.
  """

  @enforce_keys [:path, :value]
  defstruct [:path, :value, added: [], removed: []]

  @type t() :: %__MODULE__{
          path: String.t(),
          value: String.t(),
          added: [{String.t(), String.t()}],
          removed: [String.t()]
        }

  @doc "Returns a save that writes `value` under `key` of `store`."
  @spec new(Wardrik.Store.t(), Wardrik.Store.key(), term()) :: t()
  def new(store, key, value) do
    {path, text} = Wardrik.Store.encode_entry(store, key, value)
    %__MODULE__{path: path, value: text}
  end

  @doc "Adds `entries`, a value for each key of `store`, to write where the key is empty."
  @spec add(t(), Wardrik.Store.t(), %{Wardrik.Store.key() => term()}) :: t()
  def add(%__MODULE__{} = save, store, entries) do
    added = for {key, value} <- entries, do: Wardrik.Store.encode_entry(store, key, value)
    %{save | added: added ++ save.added}
  end

  @doc "Adds `keys` of `store` to remove."
  @spec remove(t(), Wardrik.Store.t(), [Wardrik.Store.key()]) :: t()
  def remove(%__MODULE__{} = save, store, keys) do
    removed = Enum.map(keys, &Wardrik.Store.build_path(store, &1))
    %{save | removed: removed ++ save.removed}
  end
end
