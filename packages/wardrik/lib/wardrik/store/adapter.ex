defmodule Wardrik.Store.Adapter do
  @moduledoc """
  Decides where a store keeps its keys. Callers use `Wardrik.Store`, not the adapter.

  [Storage](storage.md) lists the built-in adapters.

      defmodule MyApp.Store do
        @behaviour Wardrik.Store.Adapter

        def new(opts), do: Wardrik.Store.new(__MODULE__, Keyword.fetch!(opts, :name))

        # child_spec/1, put/4, lookup/2, delete/3 and keys/2 follow
      end

    * Each callback gets the config from `new/1`, and a full path with the store's scopes.
    * Values are JSON text, which `Wardrik.Store` writes and reads. Return the JSON written, though
      its spacing and key order may differ.
    * `c:lookup_many/2` and `c:entries/2` are optional. Implement them when batch reads are cheaper.
    * `c:lookup_consistent/2` is optional. Implement it when `c:lookup/2` can return a value that
      another node has already replaced, such as a copy kept on each node. Without it, a consistent
      read is a `c:lookup/2`.
    * `c:last/3` is optional. Implement it when the adapter can find the greatest path under a
      prefix in one read, such as with an ordered index. Without it, the event log finds the end of
      a log by reading one key at a time.
    * `c:awake_versions/2` is optional. Implement it when the adapter can list the agents that
      aren't asleep without reading every saved agent. Without it, the store calls `c:versions/2`.
    * `c:save/3` and `c:delete_many/2` are optional. Implement them when the adapter can write or
      remove several paths at once. Without them, the store writes or removes one path at a time.
  """

  @typedoc "The config the adapter's `new/1` built. Each callback gets it."
  @type config() :: term()

  @doc "Returns the child that runs the adapter."
  @callback child_spec(config()) :: Supervisor.child_spec()

  @doc "Writes `value` under `path`. Takes the `:if_vsn` option of `Wardrik.Store.put/4`."
  @callback put(config(), path :: String.t(), value :: String.t(), keyword()) ::
              {:ok, Wardrik.Store.vsn() | nil} | {:error, :conflict | term()}

  @doc "Returns `{value, vsn}` for `path`, or `nil`."
  @callback lookup(config(), path :: String.t()) :: {String.t(), Wardrik.Store.vsn()} | nil

  @doc "Removes `path`. Returns `:ok` if it isn't there. Takes the `:if_vsn` option of `Wardrik.Store.delete/3`."
  @callback delete(config(), path :: String.t(), keyword()) :: :ok | {:error, :conflict | term()}

  @doc "Returns every path that starts with `prefix`."
  @callback keys(config(), prefix :: String.t()) :: [String.t()]

  @doc """
  Returns `{:ok, {value, vsn}}` for `path` as the store last wrote it, or `{:ok, nil}`. Returns
  `{:error, reason}` if the store can't tell, for example when too few of its nodes answer.
  """
  @callback lookup_consistent(config(), path :: String.t()) ::
              {:ok, {String.t(), Wardrik.Store.vsn()} | nil} | {:error, term()}

  @doc "Returns `{path, value, vsn}` for each of `paths`. Paths that aren't there are left out."
  @callback lookup_many(config(), paths :: [String.t()]) :: [
              {String.t(), String.t(), Wardrik.Store.vsn()}
            ]

  @doc "Returns `{path, value, vsn}` for every path that starts with `prefix`."
  @callback entries(config(), prefix :: String.t()) :: [
              {String.t(), String.t(), Wardrik.Store.vsn()}
            ]

  @doc "Returns `{path, vsn}` for every path that starts with `prefix`, without reading values."
  @callback versions(config(), prefix :: String.t()) :: [{String.t(), Wardrik.Store.vsn()}]

  @doc """
  Returns what `c:versions/2` does, but may leave out the agents that `Wardrik.Store.Durable` saved
  as asleep. Never leaves out any other path.
  """
  @callback awake_versions(config(), prefix :: String.t()) :: [
              {String.t(), Wardrik.Store.vsn()}
            ]

  @doc """
  Returns the greatest path that starts with `prefix` and has no `/` after it, or `nil`. Paths
  compare byte by byte.

  With `:before`, the path also sorts before that path, so a caller can skip paths whose next
  byte comes after the ones it looks for.
  """
  @callback last(config(), prefix :: String.t(), before: String.t()) :: String.t() | nil

  @doc """
  Writes the value of a `Wardrik.Store.Save`, adds its `added` entries where nothing is written
  yet, and removes its `removed` paths, all at once or not at all. Takes the `:if_vsn` option of
  `Wardrik.Store.put/4`, for the value. On a conflict, it writes nothing.
  """
  @callback save(config(), Wardrik.Store.Save.t(), keyword()) ::
              {:ok, Wardrik.Store.vsn() | nil} | {:error, :conflict | term()}

  @doc "Removes `paths`. Returns `:ok` for paths that aren't there."
  @callback delete_many(config(), paths :: [String.t()]) :: :ok | {:error, term()}

  @optional_callbacks lookup_consistent: 2,
                      lookup_many: 2,
                      entries: 2,
                      versions: 2,
                      awake_versions: 2,
                      last: 3,
                      save: 3,
                      delete_many: 2
end
