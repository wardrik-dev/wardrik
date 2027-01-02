if Code.ensure_loaded?(Ecto.Adapters.SQL) do
  defmodule Wardrik.Store.Ecto do
    @moduledoc """
    Keeps keys in a Postgres table.

    It's a `Wardrik.Store.Adapter`. [Storage](storage.md) compares it with the others.

        # Through your app's repo
        store = Wardrik.Store.Ecto.new(repo: MyApp.Repo)
        children = [MyApp.Repo, {Wardrik.Store, store}]

        # Through a repo of its own
        store = Wardrik.Store.Ecto.new(url: "postgres://user:pass@db.example.com/wardrik?ssl=true")
        children = [{Wardrik.Store, store}]

      * With `:repo`, create the table with `Wardrik.Store.Ecto.Migration`. A missing table logs an
        error, but your app still boots.
      * With `:url`, it starts `Wardrik.Store.Ecto.Repo` and creates the table itself. It then builds
        `Wardrik.Store.Ecto.AwakeIndex` in the background.
      * `?ssl=true` connects over TLS, verified against the system's certificates.

    Each connection prepares a statement once and runs it again by name, so Postgres doesn't plan
    every read and write. A prefix is read as a range of keys, from the prefix up to the prefix
    followed by `U+10FFFF`, the last character of Unicode. The primary key's index answers that
    range whatever the prefix is.
    """

    @behaviour Wardrik.Store.Adapter

    alias Ecto.Adapters.SQL
    alias Wardrik.Store.Ecto.AwakeIndex
    alias Wardrik.Store.Save

    require Logger

    @table "wardrik_store"
    @deletes_at_once 1_000
    @insert "INSERT INTO #{@table} (key, value, vsn) VALUES ($1, $2::text::jsonb, $3)"
    @upsert "#{@insert} ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, vsn = EXCLUDED.vsn"
    @insert_new "#{@insert} ON CONFLICT (key) DO NOTHING"
    @update "UPDATE #{@table} SET value = $2::text::jsonb, vsn = $3 WHERE key = $1"
    @last_character "\u{10FFFF}"

    defmodule Own do
      @moduledoc false
      use Supervisor

      alias Wardrik.Store.Ecto.AwakeIndex
      alias Wardrik.Store.Ecto.Repo

      @derive {Inspect, only: []}
      @enforce_keys [:url]
      defstruct [:url]

      @type t() :: %__MODULE__{url: String.t()}

      @name Wardrik.Store.Ecto.Supervisor

      @doc """
      Starts the repo, and returns `{:error, {:already_started, pid}}` if it runs with the same url.
      Raises `ArgumentError` if it runs with another one.
      """
      @spec start_link(t()) :: Supervisor.on_start()
      def start_link(%__MODULE__{url: url}) do
        options = Repo.options(url)

        case Supervisor.start_link(__MODULE__, options, name: @name) do
          {:error, {:already_started, supervisor}} ->
            supervisor
            |> read_running_url()
            |> check_same_url(options[:url])

            {:error, {:already_started, supervisor}}

          started ->
            started
        end
      end

      @impl Supervisor
      def init(options) do
        children = [
          {Repo, options},
          %{id: :migrated, start: {Repo, :migrate, []}},
          {AwakeIndex, Repo}
        ]

        Supervisor.init(children, strategy: :rest_for_one)
      end

      defp read_running_url(supervisor) do
        {:ok, %{start: {_module, _function, [options]}}} =
          :supervisor.get_childspec(supervisor, Repo)

        options[:url]
      end

      defp check_same_url(url, url), do: :ok

      defp check_same_url(_running, _url) do
        raise ArgumentError,
              "A Wardrik.Store.Ecto store with another :url already runs in this VM, and a VM runs " <>
                "at most one. Give each store a :repo of your app instead, such as " <>
                "`repo: MyApp.OpsRepo`. To keep both in one database, give them the same :url and " <>
                "use Wardrik.Store.scope/3."
      end
    end

    @doc """
    Builds a store. Starts nothing.

    ## Options

    Give one of:

      * `:repo` - your app's repo. Point it at the primary, not a replica.
      * `:url` - a Postgres URL for a repo of its own. A VM runs at most one such repo, so a second
        store with a different `:url` raises `ArgumentError` when it starts.

    Raises `ArgumentError` if given both or neither.
    """
    @spec new(keyword()) :: Wardrik.Store.t()
    def new(opts) do
      case Keyword.take(opts, [:repo, :url]) do
        [repo: repo] ->
          Wardrik.Store.new(__MODULE__, repo)

        [url: url] ->
          Wardrik.Store.new(__MODULE__, %Own{url: url})

        _neither_or_both ->
          raise ArgumentError, "Give Wardrik.Store.Ecto a :repo or a :url, not both."
      end
    end

    @doc "Checks the store's table exists in `repo`. Logs an error if it doesn't. Returns `:ignore`."
    @spec start_link(module()) :: :ignore
    def start_link(repo) do
      case SQL.query(repo, "SELECT to_regclass($1)::text", [@table]) do
        {:ok, %{rows: [[@table]]}} -> :ok
        {:ok, _missing} -> Logger.error("#{@table} is missing; run Wardrik.Store.Ecto.Migration")
        {:error, reason} -> Logger.error("Couldn't check #{@table} is there: #{inspect(reason)}")
      end

      :ignore
    end

    @impl Wardrik.Store.Adapter
    def child_spec(%Own{} = own),
      do: %{id: __MODULE__, start: {Own, :start_link, [own]}, type: :supervisor}

    def child_spec(repo), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [repo]}}

    @impl Wardrik.Store.Adapter
    def put(%Own{}, path, value, opts), do: put(Wardrik.Store.Ecto.Repo, path, value, opts)

    def put(repo, path, value, opts) do
      vsn = :rand.uniform(0x7FFFFFFFFFFFFFFF)
      condition = Keyword.fetch(opts, :if_vsn)

      case write(repo, condition, [path, value, vsn]) do
        {:ok, %{num_rows: 1}} -> {:ok, vsn}
        {:ok, %{num_rows: 0}} -> {:error, :conflict}
        {:error, reason} -> {:error, reason}
      end
    end

    @impl Wardrik.Store.Adapter
    def lookup(%Own{}, path), do: lookup(Wardrik.Store.Ecto.Repo, path)

    def lookup(repo, path) do
      statement = "SELECT value::text, vsn FROM #{@table} WHERE key = $1"

      case query!(repo, "lookup", statement, [path]) do
        %{rows: [[value, vsn]]} -> {value, vsn}
        %{rows: []} -> nil
      end
    end

    @impl Wardrik.Store.Adapter
    def delete(%Own{}, path, opts), do: delete(Wardrik.Store.Ecto.Repo, path, opts)

    def delete(repo, path, opts) do
      case remove(repo, Keyword.fetch(opts, :if_vsn), path) do
        {:ok, %{num_rows: 1}} -> :ok
        {:ok, %{num_rows: 0}} -> gone_or_conflict(repo, path)
        {:error, reason} -> {:error, reason}
      end
    end

    @doc """
    Removes up to #{@deletes_at_once} keys in each statement, so removing many keys never holds
    their locks for long.
    """
    @impl Wardrik.Store.Adapter
    def delete_many(%Own{}, paths), do: delete_many(Wardrik.Store.Ecto.Repo, paths)

    def delete_many(repo, paths) do
      paths
      |> Enum.chunk_every(@deletes_at_once)
      |> Enum.map(&query(repo, "delete_many", "DELETE FROM #{@table} WHERE key = ANY($1)", [&1]))
      |> Enum.find_value(:ok, &find_error/1)
    end

    defp find_error({:ok, _deleted}), do: nil
    defp find_error({:error, reason}), do: {:error, reason}

    @doc """
    Writes the whole save in one statement, so Postgres commits once for a save however many entries
    it adds and removes.
    """
    @impl Wardrik.Store.Adapter
    def save(%Own{}, save, opts), do: save(Wardrik.Store.Ecto.Repo, save, opts)

    def save(repo, %Save{} = save, opts) do
      vsn = :rand.uniform(0x7FFFFFFFFFFFFFFF)
      {keys, values} = Enum.unzip(save.added)
      args = [save.path, save.value, vsn, keys, values, save.removed]

      case write_save(repo, Keyword.fetch(opts, :if_vsn), args) do
        {:ok, %{rows: [[1]]}} -> {:ok, vsn}
        {:ok, %{rows: [[0]]}} -> {:error, :conflict}
        {:error, reason} -> {:error, reason}
      end
    end

    @impl Wardrik.Store.Adapter
    def keys(%Own{}, prefix), do: keys(Wardrik.Store.Ecto.Repo, prefix)

    def keys(repo, prefix) do
      %{rows: rows} =
        query!(
          repo,
          "keys",
          "SELECT key FROM #{@table} WHERE key >= $1 AND key < $2 ORDER BY key",
          [prefix, past(prefix)]
        )

      Enum.map(rows, fn [key] -> key end)
    end

    @impl Wardrik.Store.Adapter
    def lookup_many(%Own{}, paths), do: lookup_many(Wardrik.Store.Ecto.Repo, paths)

    def lookup_many(repo, paths) do
      %{rows: rows} =
        query!(
          repo,
          "lookup_many",
          "SELECT key, value::text, vsn FROM #{@table} WHERE key = ANY($1)",
          [paths]
        )

      for [key, value, vsn] <- rows, do: {key, value, vsn}
    end

    @impl Wardrik.Store.Adapter
    def entries(%Own{}, prefix), do: entries(Wardrik.Store.Ecto.Repo, prefix)

    def entries(repo, prefix) do
      %{rows: rows} =
        query!(
          repo,
          "entries",
          "SELECT key, value::text, vsn FROM #{@table} WHERE key >= $1 AND key < $2 ORDER BY key",
          [prefix, past(prefix)]
        )

      for [key, value, vsn] <- rows, do: {key, value, vsn}
    end

    @impl Wardrik.Store.Adapter
    def versions(%Own{}, prefix), do: versions(Wardrik.Store.Ecto.Repo, prefix)

    def versions(repo, prefix) do
      %{rows: rows} =
        query!(
          repo,
          "versions",
          "SELECT key, vsn FROM #{@table} WHERE key >= $1 AND key < $2 ORDER BY key",
          [prefix, past(prefix)]
        )

      for [key, vsn] <- rows, do: {key, vsn}
    end

    @doc "Reads `Wardrik.Store.Ecto.AwakeIndex` where it's built, and does what `versions/2` does where it isn't."
    @impl Wardrik.Store.Adapter
    def awake_versions(%Own{}, prefix), do: awake_versions(Wardrik.Store.Ecto.Repo, prefix)

    def awake_versions(repo, "durable:" <> _rest = prefix) do
      repo
      |> AwakeIndex.built?()
      |> read_awake(repo, prefix)
    end

    def awake_versions(repo, prefix), do: versions(repo, prefix)

    defp read_awake(false, repo, prefix), do: versions(repo, prefix)

    defp read_awake(true, repo, prefix) do
      statement =
        "SELECT key, vsn FROM #{@table} WHERE #{AwakeIndex.condition()} AND key >= $1 AND key < $2 ORDER BY key"

      %{rows: rows} = query!(repo, "awake_versions", statement, [prefix, past(prefix)])
      for [key, vsn] <- rows, do: {key, vsn}
    end

    @doc """
    Reads the table's primary key backwards from the upper bound, in one query. The key's `"C"`
    collation sorts it byte by byte, so the index answers without a sort. Rows under the prefix
    that have a `/` after it are passed over inside the query.
    """
    @impl Wardrik.Store.Adapter
    def last(%Own{}, prefix, opts), do: last(Wardrik.Store.Ecto.Repo, prefix, opts)

    def last(repo, prefix, opts) do
      past = past(prefix)

      upper =
        opts
        |> Keyword.get(:before, past)
        |> min(past)

      %{rows: rows} =
        query!(
          repo,
          "last",
          """
          SELECT key FROM #{@table}
          WHERE key >= $1 AND key < $2 AND strpos(substr(key, char_length($1) + 1), '/') = 0
          ORDER BY key DESC LIMIT 1
          """,
          [prefix, upper]
        )

      Enum.find_value(rows, fn [key] -> key end)
    end

    defp past(prefix), do: prefix <> @last_character

    defp write(repo, :error, args), do: query(repo, "put", @upsert, args)
    defp write(repo, {:ok, nil}, args), do: query(repo, "put_new", @insert_new, args)

    defp write(repo, {:ok, vsn}, args) when is_integer(vsn),
      do: query(repo, "put_over", "#{@update} AND vsn = $4", args ++ [vsn])

    defp write(_repo, {:ok, _not_a_vsn}, _args), do: {:ok, %{num_rows: 0}}

    defp write_save(repo, :error, args),
      do: query(repo, "save", build_save(@upsert), args)

    defp write_save(repo, {:ok, nil}, args),
      do: query(repo, "save_new", build_save(@insert_new), args)

    defp write_save(repo, {:ok, vsn}, args) when is_integer(vsn),
      do: query(repo, "save_over", build_save("#{@update} AND vsn = $7"), args ++ [vsn])

    defp write_save(_repo, {:ok, _not_a_vsn}, _args), do: {:ok, %{rows: [[0]]}}

    defp build_save(write) do
      """
      WITH written AS (#{write} RETURNING 1),
      added AS (
        INSERT INTO #{@table} (key, value, vsn)
        SELECT entry.key, entry.value::jsonb, $3
        FROM unnest($4::text[], $5::text[]) AS entry (key, value)
        WHERE EXISTS (SELECT 1 FROM written)
        ON CONFLICT (key) DO NOTHING
      ),
      removed AS (
        DELETE FROM #{@table} WHERE key = ANY($6::text[]) AND EXISTS (SELECT 1 FROM written)
      )
      SELECT count(*)::int FROM written
      """
    end

    defp remove(repo, :error, path),
      do: query(repo, "delete", "DELETE FROM #{@table} WHERE key = $1", [path])

    defp remove(repo, {:ok, vsn}, path) when is_integer(vsn) do
      statement = "DELETE FROM #{@table} WHERE key = $1 AND vsn = $2"
      query(repo, "delete_version", statement, [path, vsn])
    end

    defp remove(_repo, {:ok, _not_a_vsn}, _path), do: {:ok, %{num_rows: 0}}

    defp gone_or_conflict(repo, path) do
      if lookup(repo, path) == nil, do: :ok, else: {:error, :conflict}
    end

    defp query(repo, name, statement, args),
      do: SQL.query(repo, statement, args, cache_statement: "#{@table}_#{name}")

    defp query!(repo, name, statement, args),
      do: SQL.query!(repo, statement, args, cache_statement: "#{@table}_#{name}")
  end
end
