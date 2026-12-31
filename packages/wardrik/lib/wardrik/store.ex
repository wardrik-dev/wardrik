defmodule Wardrik.Store do
  @moduledoc """
  Keeps everything that Wardrik saves, such as agents, conversations and events.

  You choose where with Wardrik's `:store` option: on disk, in your app's Postgres, in S3 or in memory.
  Without the option, Wardrik keeps everything in memory, and a restart deletes it.

      store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app"}

  [Storage](storage.md) helps you choose. Most apps need only that option. The rest of this page is for
  code that keeps its own data in the store, which works like a map of string keys to values:

      store = Wardrik.Store.ETS.new(name: MyApp.Store)
      children = [{Wardrik.Store, store}]

      mine = Wardrik.Store.scope(store, "my_app")
      {:ok, vsn} = Wardrik.Store.put(mine, "settings/theme", "dark", if_vsn: nil)

  The adapter decides where keys are kept. See `Wardrik.Store.ETS`, `Wardrik.Store.EKV` and
  `Wardrik.Store.Ecto`.

  Values are kept as JSON, `{"version": n, "value": ...}`, in the `Wardrik.Format` the
  scope names.
  """

  alias Wardrik.Store.Adapter
  alias Wardrik.Store.Format
  alias Wardrik.Store.Save
  alias Wardrik.Store.UnreadableError

  @enforce_keys [:adapter, :config]
  defstruct [:adapter, :config, scope: "", format: Format.JSON]

  @typedoc "A store, scoped or not, and the `Wardrik.Format` of what it keeps."
  @type t() :: %__MODULE__{
          adapter: module(),
          config: Adapter.config(),
          scope: String.t(),
          format: module()
        }

  @typedoc "A key within a scope."
  @type key() :: String.t()

  @typedoc "The version an adapter stamps a write with."
  @type vsn() :: term()

  @scope_name ~r/^[a-z][a-z0-9_]*$/

  @doc "Builds a store over `adapter`. Adapters call this from their own `new/1`."
  @spec new(module(), Adapter.config()) :: t()
  def new(adapter, config) when is_atom(adapter),
    do: %__MODULE__{adapter: adapter, config: config}

  @doc """
  Returns the child spec that runs the store. Starts nothing if it's already running.

      children = [{Wardrik.Store, store}]
  """
  @spec child_spec(t()) :: Supervisor.child_spec()
  def child_spec(%__MODULE__{adapter: adapter, config: config}) do
    %{start: start} = spec = adapter.child_spec(config)
    Supervisor.child_spec(%{spec | start: {__MODULE__, :start_once, [start]}}, id: __MODULE__)
  end

  @doc false
  @spec start_once({module(), atom(), [term()]}) :: Supervisor.on_start_child()
  def start_once({module, function, args}) do
    case apply(module, function, args) do
      {:error, {:already_started, _pid}} -> :ignore
      started -> started
    end
  end

  @doc """
  Returns the store nested under the scope `name`. Keys in one scope never match another's.

      mine = Wardrik.Store.scope(store, "my_app")
      themes = Wardrik.Store.scope(store, "my_app", format: MyApp.Theme)

  `name` is lowercase letters, digits and underscores, starting with a letter. Raises
  `ArgumentError` otherwise.

  ## Options

    * `:format` - the `Wardrik.Format` values are written and read in.
      `Wardrik.Store.Format.JSON` unless given, whatever the outer scope's.
  """
  @spec scope(t(), String.t(), format: module()) :: t()
  def scope(%__MODULE__{} = store, name, opts \\ []) when is_binary(name) do
    if Regex.match?(@scope_name, name),
      do: %{
        store
        | scope: join_scope(store.scope, name),
          format: Keyword.get(opts, :format, Format.JSON)
      },
      else: raise(ArgumentError, not_a_scope_name(name))
  end

  @doc """
  Writes `value` under `key`. Returns `{:ok, vsn}`.

      {:ok, vsn} = Wardrik.Store.put(store, "settings/theme", "dark", if_vsn: nil)
      {:ok, _vsn} = Wardrik.Store.put(store, "settings/theme", "light", if_vsn: vsn)
      {:error, :conflict} = Wardrik.Store.put(store, "settings/theme", "blue", if_vsn: vsn)

  ## Options

    * `:if_vsn` - writes only over this version, or only where `key` is empty when `nil`.
      Returns `{:error, :conflict}` otherwise. Without it, some adapters return `{:ok, nil}`.
  """
  @spec put(t(), key(), term(), if_vsn: vsn() | nil) ::
          {:ok, vsn() | nil} | {:error, :conflict | term()}
  def put(%__MODULE__{} = store, key, value, opts \\ []) when is_binary(key),
    do:
      store.adapter.put(store.config, path(store, key), Format.encode(store.format, value), opts)

  @doc "Returns the value under `key`, or `nil`."
  @spec get(t(), key()) :: term() | nil
  def get(%__MODULE__{} = store, key) do
    case lookup(store, key) do
      {value, _vsn} -> value
      nil -> nil
    end
  end

  @doc """
  Returns `{value, vsn}` for `key`, or `nil`.

  Raises `Wardrik.Store.UnreadableError` where the scope's format can't read the value.
  """
  @spec lookup(t(), key()) :: {term(), vsn()} | nil
  def lookup(%__MODULE__{} = store, key) when is_binary(key) do
    case store.adapter.lookup(store.config, path(store, key)) do
      {text, vsn} -> {read(store, key, text), vsn}
      nil -> nil
    end
  end

  @doc """
  Returns `{:ok, {value, vsn}}` for `key` as the store last wrote it, or `{:ok, nil}`.

  `lookup/2` can return a value that another node has already replaced, where the adapter keeps
  a copy on each node. `lookup_consistent/2` asks the store's nodes instead, so it costs more.
  If the store can't answer, for example when too few of its nodes are connected, it returns
  `{:error, reason}`. Where the adapter doesn't implement
  `c:Wardrik.Store.Adapter.lookup_consistent/2`, every `lookup/2` is already consistent, and
  `lookup_consistent/2` is a `lookup/2`.

  Raises `Wardrik.Store.UnreadableError` where the scope's format can't read the value.
  """
  @spec lookup_consistent(t(), key()) :: {:ok, {term(), vsn()} | nil} | {:error, term()}
  def lookup_consistent(%__MODULE__{} = store, key) when is_binary(key) do
    case fetch_consistent(store, path(store, key)) do
      {:ok, {text, vsn}} -> {:ok, {read(store, key, text), vsn}}
      {:ok, nil} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  end

  defp fetch_consistent(%__MODULE__{adapter: adapter, config: config}, path) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :lookup_consistent, 2),
      do: adapter.lookup_consistent(config, path),
      else: {:ok, adapter.lookup(config, path)}
  end

  @doc """
  Removes `key`. Returns `:ok`, also when `key` isn't there.

  ## Options

    * `:if_vsn` - removes only this version. Returns `{:error, :conflict}` otherwise.
  """
  @spec delete(t(), key(), if_vsn: vsn()) :: :ok | {:error, :conflict | term()}
  def delete(%__MODULE__{} = store, key, opts \\ []) when is_binary(key),
    do: store.adapter.delete(store.config, path(store, key), opts)

  @doc """
  Removes `keys`. Returns `:ok`, also for keys that aren't there. If the store can't remove some of
  them, returns the first error, and the others are removed.
  """
  @spec delete_many(t(), [key()]) :: :ok | {:error, term()}
  def delete_many(%__MODULE__{} = store, keys) when is_list(keys) do
    paths = Enum.map(keys, &path(store, &1))

    if exports?(store.adapter, :delete_many, 2),
      do: store.adapter.delete_many(store.config, paths),
      else: delete_each(store, paths)
  end

  defp delete_each(%__MODULE__{adapter: adapter, config: config}, paths) do
    paths
    |> Enum.map(&adapter.delete(config, &1, []))
    |> Enum.find(:ok, &match?({:error, _reason}, &1))
  end

  @doc """
  Writes a `Wardrik.Store.Save`: a value, and the entries that are added and removed with it.
  Returns `{:ok, vsn}` with the value's version.

      save = Wardrik.Store.Save.new(store, "agt_1", state)
      {:ok, vsn} = Wardrik.Store.save(store, save, if_vsn: nil)

  Where the adapter implements `c:Wardrik.Store.Adapter.save/3`, everything is written at once or
  not at all. With other adapters, the store takes these steps:

  1. It writes the added entries. If one fails, the save stops and returns the error.
  2. It writes the value. If that fails, the save returns the error, and the added entries stay.
  3. It removes the removed entries. An entry it can't remove stays.

  Takes the `:if_vsn` option of `put/4`, for the value.
  """
  @spec save(t(), Save.t(), if_vsn: vsn() | nil) ::
          {:ok, vsn() | nil} | {:error, :conflict | term()}
  def save(%__MODULE__{} = store, %Save{} = save, opts \\ []) do
    if exports?(store.adapter, :save, 3),
      do: store.adapter.save(store.config, save, opts),
      else: save_in_steps(store, save, opts)
  end

  defp save_in_steps(%__MODULE__{adapter: adapter, config: config} = store, save, opts) do
    with :ok <- add_each(store, save.added),
         {:ok, vsn} <- adapter.put(config, save.path, save.value, opts) do
      _removed = delete_each(store, save.removed)
      {:ok, vsn}
    end
  end

  defp add_each(%__MODULE__{adapter: adapter, config: config}, entries) do
    Enum.reduce_while(entries, :ok, fn {path, text}, :ok ->
      case adapter.put(config, path, text, if_vsn: nil) do
        {:ok, _vsn} -> {:cont, :ok}
        {:error, :conflict} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp exports?(adapter, name, arity),
    do: Code.ensure_loaded?(adapter) and function_exported?(adapter, name, arity)

  @doc "Returns the scope's keys that start with `prefix`, sorted."
  @spec keys(t(), String.t()) :: [key()]
  def keys(%__MODULE__{} = store, prefix \\ "") when is_binary(prefix) do
    root = path(store, "")
    paths = store.adapter.keys(store.config, root <> prefix)

    paths
    |> Enum.map(&String.replace_prefix(&1, root, ""))
    |> Enum.sort()
  end

  @doc "Returns `%{key => {value, vsn}}` for `keys`. Keys that aren't there are left out."
  @spec lookup_many(t(), [key()]) :: %{key() => {term(), vsn()}}
  def lookup_many(%__MODULE__{} = store, keys) when is_list(keys) do
    paths = Map.new(keys, &{path(store, &1), &1})

    for {path, text, vsn} <- many(store, Map.keys(paths)),
        key = Map.fetch!(paths, path),
        into: %{},
        do: {key, {read(store, key, text), vsn}}
  end

  @doc "Returns `{key, value, vsn}` for each of the scope's keys that starts with `prefix`, sorted by key."
  @spec entries(t(), String.t()) :: [{key(), term(), vsn()}]
  def entries(%__MODULE__{} = store, prefix \\ "") when is_binary(prefix) do
    root = path(store, "")

    store
    |> list(root <> prefix)
    |> Enum.map(fn {path, text, vsn} ->
      key = String.replace_prefix(path, root, "")
      {key, read(store, key, text), vsn}
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  @doc """
  Returns `{key, vsn}` for each of the scope's keys that starts with `prefix`, sorted by key.
  Reads no values, so it costs what `keys/2` does where the adapter implements
  `c:Wardrik.Store.Adapter.versions/2`.
  """
  @spec versions(t(), String.t()) :: [{key(), vsn()}]
  def versions(%__MODULE__{adapter: adapter, config: config} = store, prefix \\ "")
      when is_binary(prefix) do
    root = path(store, "")

    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :versions, 2) do
      config
      |> adapter.versions(root <> prefix)
      |> Enum.map(fn {path, vsn} -> {String.replace_prefix(path, root, ""), vsn} end)
      |> Enum.sort_by(&elem(&1, 0))
    else
      for {key, _value, vsn} <- entries(store, prefix), do: {key, vsn}
    end
  end

  @doc """
  Returns what `versions/2` does, but may leave out the agents that `Wardrik.Store.Durable` saved as
  asleep. A store whose adapter implements `c:Wardrik.Store.Adapter.awake_versions/2` leaves them
  out, so the listing stays fast however many agents sleep.
  """
  @spec awake_versions(t(), String.t()) :: [{key(), vsn()}]
  def awake_versions(%__MODULE__{adapter: adapter, config: config} = store, prefix)
      when is_binary(prefix) do
    root = path(store, "")

    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :awake_versions, 2) do
      config
      |> adapter.awake_versions(root <> prefix)
      |> Enum.map(fn {path, vsn} -> {String.replace_prefix(path, root, ""), vsn} end)
      |> Enum.sort_by(&elem(&1, 0))
    else
      versions(store, prefix)
    end
  end

  @doc """
  Returns the greatest of the scope's keys that starts with `prefix` and has no `/` after it, or
  `nil`. Keys compare byte by byte, so zero-padded numbers sort in order.

      Wardrik.Store.last(store, "events/agt_1/", before: "events/agt_1/:")

  You can call it only on a store whose adapter implements `c:Wardrik.Store.Adapter.last/3`.
  Check `last?/1` once, where the store is first given, and choose another way to find the key
  where it returns `false`.

  ## Options

    * `:before` - a key the result sorts before.
  """
  @spec last(t(), String.t(), before: key()) :: key() | nil
  def last(%__MODULE__{adapter: adapter, config: config} = store, prefix, opts \\ [])
      when is_binary(prefix) do
    root = path(store, "")
    bounds = for {:before, key} <- opts, do: {:before, root <> key}

    config
    |> adapter.last(root <> prefix, bounds)
    |> strip_root(root)
  end

  @doc "Returns whether the store's adapter implements `c:Wardrik.Store.Adapter.last/3`."
  @spec last?(t()) :: boolean()
  def last?(%__MODULE__{adapter: adapter}),
    do: Code.ensure_loaded?(adapter) and function_exported?(adapter, :last, 3)

  defp strip_root(nil, _root), do: nil
  defp strip_root(path, root), do: String.replace_prefix(path, root, "")

  @doc false
  @spec list_paths(t()) :: [{String.t(), vsn()}]
  def list_paths(%__MODULE__{adapter: adapter, config: config} = store) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :versions, 2),
      do: adapter.versions(config, ""),
      else: for({path, _text, vsn} <- list(store, ""), do: {path, vsn})
  end

  @doc false
  @spec lookup_paths(t(), [String.t()]) :: [{String.t(), String.t(), vsn()}]
  def lookup_paths(%__MODULE__{} = store, paths), do: many(store, paths)

  defp many(%__MODULE__{adapter: adapter, config: config}, paths) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :lookup_many, 2),
      do: adapter.lookup_many(config, paths),
      else: one_by_one(adapter, config, paths)
  end

  defp list(%__MODULE__{adapter: adapter, config: config}, prefix) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :entries, 2),
      do: adapter.entries(config, prefix),
      else: one_by_one(adapter, config, adapter.keys(config, prefix))
  end

  defp one_by_one(adapter, config, paths) do
    for path <- paths, {value, vsn} <- [adapter.lookup(config, path)], do: {path, value, vsn}
  end

  defp read(store, key, text) do
    case Format.decode(store.format, text) do
      {:ok, value} -> value
      {:error, reason} -> raise UnreadableError, scope: store.scope, key: key, reason: reason
    end
  end

  defp join_scope("", name), do: name
  defp join_scope(scope, name), do: scope <> "/" <> name

  @doc false
  @spec encode_entry(t(), key(), term()) :: {String.t(), String.t()}
  def encode_entry(%__MODULE__{} = store, key, value),
    do: {path(store, key), Format.encode(store.format, value)}

  @doc false
  @spec build_path(t(), key()) :: String.t()
  def build_path(%__MODULE__{} = store, key), do: path(store, key)

  defp path(%__MODULE__{scope: scope}, key), do: scope <> ":" <> key

  defp not_a_scope_name(name),
    do: "A scope's name is lowercase letters, digits and underscores, got: #{inspect(name)}"
end
