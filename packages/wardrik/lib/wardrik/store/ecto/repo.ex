if Code.ensure_loaded?(Ecto.Adapters.Postgres) do
  defmodule Wardrik.Store.Ecto.Repo do
    @moduledoc """
    The repo a `Wardrik.Store.Ecto` store starts when given a `:url`. A VM runs at most one.

    [Storage](storage.md) shows both ways to use Postgres.

    Its migrations run under a Postgres advisory lock, so nodes migrate one at a time.
    """

    use Ecto.Repo, otp_app: :wardrik, adapter: Ecto.Adapters.Postgres

    @migrations [{1, Wardrik.Store.Ecto.Repo.V1}, {2, Wardrik.Store.Ecto.Repo.V2}]

    @queue [queue_target: 1_000, queue_interval: 5_000]

    @doc """
    Returns the repo's start options for `url`. Adds TLS options if `url` has `ssl=true`.

    When every connection is busy, a query waits for one. It fails with
    `DBConnection.ConnectionError` only after queries have waited longer than `queue_target`
    milliseconds throughout `queue_interval` milliseconds, and it has waited twice
    `queue_target` itself. The URL can set `pool_size`, which is 10 unless set, `queue_target`,
    1000 unless set, and `queue_interval`, 5000 unless set:

        Wardrik.Store.Ecto.Repo.options("postgres://localhost/wardrik?pool_size=20&queue_target=2000")
    """
    @spec options(String.t()) :: keyword()
    def options(url) do
      %URI{host: host, query: query} = parsed = URI.parse(url)
      params = URI.decode_query(query || "")
      {ssl, rest} = Map.pop(params, "ssl")
      {queue, rest} = Map.split(rest, ["queue_target", "queue_interval"])
      url = URI.to_string(%{parsed | query: if(rest != %{}, do: URI.encode_query(rest))})

      [url: url, log: false] ++
        read_queue(queue) ++ if(ssl == "true", do: [ssl: tls(host)], else: [])
    end

    defp read_queue(params) do
      Enum.map(@queue, fn {name, default} ->
        {name, read_milliseconds(params[Atom.to_string(name)], default)}
      end)
    end

    defp read_milliseconds(nil, default), do: default

    defp read_milliseconds(text, _default) do
      case Integer.parse(text) do
        {milliseconds, ""} when milliseconds > 0 -> milliseconds
        _not_a_number -> raise ArgumentError, "queue_target and queue_interval are milliseconds"
      end
    end

    @impl Ecto.Repo
    def init(_context, config),
      do:
        {:ok,
         Keyword.merge(config,
           migration_source: "wardrik_store_migrations",
           migration_lock: :pg_advisory_lock
         )}

    defp tls(host),
      do: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: to_charlist(host),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]

    @doc "Runs the migrations the store's table needs. Returns `:ignore`, so it can run as a child."
    @spec migrate() :: :ignore
    def migrate do
      _ran = Ecto.Migrator.run(__MODULE__, @migrations, :up, all: true, log: false)
      :ignore
    end
  end

  defmodule Wardrik.Store.Ecto.Repo.V1 do
    @moduledoc false
    use Ecto.Migration

    @spec up() :: :ok
    def up, do: Wardrik.Store.Ecto.Migration.up(version: 1)
    @spec down() :: :ok
    def down, do: Wardrik.Store.Ecto.Migration.down(version: 1)
  end

  defmodule Wardrik.Store.Ecto.Repo.V2 do
    @moduledoc false
    use Ecto.Migration

    @spec up() :: :ok
    def up, do: Wardrik.Store.Ecto.Migration.up(version: 2)
    @spec down() :: :ok
    def down, do: Wardrik.Store.Ecto.Migration.down(version: 2)
  end
end
