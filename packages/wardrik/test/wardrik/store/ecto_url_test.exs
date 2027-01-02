if System.get_env("DATABASE_URL") do
  defmodule Wardrik.Store.EctoURLTest do
    use ExUnit.Case, async: true
    use Wardrik.Store.Conformance
    use Wardrik.Store.LastConformance

    alias Ecto.Adapters.SQL
    alias Wardrik.Store
    alias Wardrik.Store.Ecto.AwakeIndex
    alias Wardrik.Store.Ecto.Repo

    setup_all do
      url = System.fetch_env!("DATABASE_URL")
      store = Store.Ecto.new(url: url)
      start_supervised!({Wardrik.Store, store})
      %{store: store, url: url}
    end

    test "migrates its own table before it keeps anything, once", %{store: store, url: url} do
      assert {:ok, _vsn} = Wardrik.Store.put(store, "a", 1)
      assert Repo.migrate() == :ignore

      assert %{rows: [[2]]} =
               SQL.query!(
                 Repo,
                 "SELECT count(*) FROM wardrik_store_migrations"
               )

      refute inspect(store) =~ url
    end

    for {define, scope} <- [define_unscoped: "durable", define_scoped: "support/durable"] do
      test "lists every agent until the index of #{scope} is built, and builds an interrupted one again",
           %{store: store} do
        index = AwakeIndex.unquote(define)()
        prefix = unquote(scope) <> ":nap/"
        assert AwakeIndex.build(Repo) == :ok
        interrupt_build(index.name)
        refute AwakeIndex.built?(index, Repo)

        asleep = Base.encode64(<<119, 6, "status", 119, 17, "stopped_permanent">>)
        durable = %{store | scope: unquote(scope)}
        {:ok, vsn} = Wardrik.Store.put(durable, "nap/a", %{"meta" => asleep})

        assert Store.Ecto.awake_versions(Repo, prefix) == [{prefix <> "a", vsn}]
        assert AwakeIndex.build(Repo) == :ok
        assert AwakeIndex.built?(index, Repo)
        assert Store.Ecto.awake_versions(Repo, prefix) == []
      end
    end

    defp interrupt_build(name) do
      SQL.query!(Repo, "DROP INDEX #{name}")
      SQL.query!(Repo, "CREATE INDEX #{name} ON wardrik_store (vsn)")

      SQL.query!(
        Repo,
        "UPDATE pg_index SET indisvalid = false WHERE indexrelid = to_regclass('#{name}')"
      )
    end

    test "connects over TLS where the url says so" do
      assert [{:verify, :verify_peer} | _rest] =
               Repo.options("postgres://u:p@db.example.com/w?ssl=true")[:ssl]

      assert Repo.options("postgres://u:p@db.example.com/w?ssl=true&x=1")[:url] ==
               "postgres://u:p@db.example.com/w?x=1"

      options = Repo.options("postgres://u:p@localhost/w")
      refute Keyword.has_key?(options, :ssl)
    end

    test "lets a query wait for a busy pool, as long as the url says" do
      options = Repo.options("postgres://u:p@localhost/w")
      assert options[:queue_target] == 1_000
      assert options[:queue_interval] == 5_000

      options =
        Repo.options("postgres://u:p@localhost/w?queue_target=200&queue_interval=900&pool_size=4")

      assert options[:queue_target] == 200
      assert options[:queue_interval] == 900
      assert options[:url] == "postgres://u:p@localhost/w?pool_size=4"

      assert_raise ArgumentError, fn ->
        Repo.options("postgres://u:p@localhost/w?queue_target=x")
      end
    end

    test "refuses a second store with another url, and shares one with the same url", %{url: url} do
      assert start_store(url, :same) == {:ok, :undefined}

      assert {:error, {{:EXIT, {%ArgumentError{message: message}, _stack}}, _child} = reason} =
               start_store("postgres://u:hidden@localhost/other", :other)

      assert message =~ "another :url already runs"
      refute inspect(reason, limit: :infinity, printable_limit: :infinity) =~ "hidden"
    end

    defp start_store(url, id) do
      store = Store.Ecto.new(url: url)

      {Wardrik.Store, store}
      |> Supervisor.child_spec(id: id)
      |> start_supervised()
    end

    test "takes a repo or a url, not both" do
      assert_raise ArgumentError, fn -> Store.Ecto.new(repo: R, url: "postgres://x") end
      assert_raise ArgumentError, fn -> Store.Ecto.new([]) end
    end
  end
end
