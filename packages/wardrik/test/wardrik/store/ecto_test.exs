if System.get_env("DATABASE_URL") do
  defmodule Wardrik.Store.EctoTest do
    use ExUnit.Case, async: true
    use Wardrik.Store.Conformance
    use Wardrik.Store.LastConformance
    use Wardrik.Store.DurableConformance
    use Wardrik.Store.DurablePagesConformance

    alias DurableServer.Meta
    alias DurableServer.StoredState
    alias Ecto.Adapters.SQL
    alias Wardrik.Store
    alias Wardrik.Store.Durable
    alias Wardrik.Store.Save
    alias Wardrik.Store.TestRepo

    setup_all do
      # A schema of their own, so dropping the table never pulls it from the suite's other tests.
      start_supervised!(
        {TestRepo,
         url: System.fetch_env!("DATABASE_URL"),
         log: false,
         parameters: [search_path: "wardrik_ecto_test"]}
      )

      SQL.query!(TestRepo, "CREATE SCHEMA IF NOT EXISTS wardrik_ecto_test")

      migrations = [
        {1, Wardrik.Store.TestMigration},
        {2, Wardrik.Store.TestIndexMigration},
        {3, Wardrik.Store.TestScopedIndexMigration}
      ]

      Ecto.Migrator.run(TestRepo, migrations, :down, all: true, log: false)

      {:ignore, missing} =
        ExUnit.CaptureLog.with_log(fn -> Store.Ecto.start_link(TestRepo) end)

      Ecto.Migrator.run(TestRepo, migrations, :up, all: true, log: false)

      store = Store.Ecto.new(repo: TestRepo)
      start_supervised!({Wardrik.Store, store})
      %{store: store, missing: missing}
    end

    test "logs that its table is missing, and starts anyway", %{missing: missing} do
      assert missing =~ "run Wardrik.Store.Ecto.Migration"
    end

    test "reads a prefix by the primary key, also with a plan made for any prefix", %{
      store: store
    } do
      TestRepo.checkout(fn ->
        SQL.query!(TestRepo, "SET plan_cache_mode = force_generic_plan")
        SQL.query!(TestRepo, "SET enable_seqscan = off")

        for read <- [&Wardrik.Store.keys/2, &Wardrik.Store.entries/2, &Wardrik.Store.versions/2],
            do: read.(store, "plans/")

        plans = list_prefix_plans()
        SQL.query!(TestRepo, "RESET ALL")

        assert [_keys, _entries, _versions] = plans
        for plan <- plans, do: assert(plan =~ "Index Cond: ((key >= $1) AND (key < $2))")
      end)
    end

    defp list_prefix_plans do
      %{rows: rows} =
        SQL.query!(
          TestRepo,
          "SELECT name FROM pg_prepared_statements WHERE statement LIKE '%WHERE key >= $1 AND key < $2 ORDER BY key'"
        )

      for [name] <- rows do
        %{rows: lines} = SQL.query!(TestRepo, "EXPLAIN EXECUTE #{name}('a', 'b')")
        Enum.join(lines, "\n")
      end
    end

    test "adds no entries when a save conflicts", %{store: store} do
      {:ok, _vsn} = Wardrik.Store.put(store, "atomic", 1, if_vsn: nil)

      save =
        store
        |> Save.new("atomic", 2)
        |> Save.add(store, %{"atomic/page" => 1})

      assert {:error, :conflict} = Wardrik.Store.save(store, save, if_vsn: nil)
      assert Wardrik.Store.keys(store, "atomic") == ["atomic"]
    end

    test "deletes more keys than one statement takes", %{store: store} do
      keys = Enum.map(1..1_001, &"many/#{&1}")
      save = Save.new(store, "many", 1)

      {:ok, _vsn} =
        Wardrik.Store.save(store, Save.add(save, store, Map.from_keys(keys, 1)))

      assert :ok = Wardrik.Store.delete_many(store, keys)
      assert Wardrik.Store.keys(store, "many") == ["many"]
    end

    test "has no migration past the versions it knows" do
      assert_raise ArgumentError, ~r/no version 5/, fn ->
        Store.Ecto.Migration.up(version: 5)
      end
    end

    describe "a background job's listing" do
      setup %{store: store} do
        {:ok, %{state: backend}} = Durable.init_backend(store: store)
        %{backend: backend}
      end

      test "leaves out only sleeping agents, wherever the status is in the saved term", %{
        backend: backend
      } do
        statuses = [
          :running,
          :crashed,
          :permanently_crashed,
          :stopped_graceful,
          :stopped_permanent,
          :deleting,
          :cordoned
        ]

        for status <- statuses, size <- 1..3 do
          reason = String.duplicate("x", size)
          meta = Meta.put_status(%Meta{crash_history: [%{reason: reason}]}, status)
          save(backend, "statuses/#{status}/#{size}", meta)
        end

        expected =
          for status <- statuses -- [:stopped_permanent],
              size <- 1..3,
              do: "statuses/#{status}/#{size}"

        assert list_awake(backend, "statuses/") == Enum.sort(expected)
      end

      test "follows an agent that falls asleep and wakes", %{backend: backend} do
        for {status, listed} <- [
              running: ["naps/a"],
              stopped_permanent: [],
              running: ["naps/a"]
            ] do
          save(backend, "naps/a", Meta.put_status(%Meta{}, status))
          assert list_awake(backend, "naps/") == listed
        end
      end

      test "keeps a state whose metadata can't be read", %{backend: backend, store: store} do
        durable = Wardrik.Store.scope(store, "durable")

        for {meta, n} <- Enum.with_index(["not base64!", 1, nil, %{"a" => 1}]),
            do: {:ok, _vsn} = Wardrik.Store.put(durable, "odd/#{n}", %{"meta" => meta})

        {:ok, _vsn} = Wardrik.Store.put(durable, "odd/4", "text")
        assert list_awake(backend, "odd/") == for(n <- 0..4, do: "odd/#{n}")
      end

      test "reads the index, also with a plan made for any prefix" do
        TestRepo.checkout(fn ->
          SQL.query!(TestRepo, "SET plan_cache_mode = force_generic_plan")
          SQL.query!(TestRepo, "SET enable_seqscan = off")
          Store.Ecto.awake_versions(TestRepo, "durable:plans/")
          Store.Ecto.awake_versions(TestRepo, "support/durable:plans/")
          unscoped = explain("wardrik_store_awake_versions('durable:a', 'durable:b')")
          scoped = explain("wardrik_store_scoped_awake_versions('s/durable:a', 's/durable:b')")
          SQL.query!(TestRepo, "RESET ALL")

          assert unscoped =~ ~r/(on|using) wardrik_store_awake/
          assert scoped =~ ~r/(on|using) wardrik_store_scoped_awake/
        end)
      end

      test "leaves out a scope's sleeping agents, and lists no other scope's", %{store: store} do
        scopes = [
          Wardrik.Store.scope(store, "support"),
          Wardrik.Store.scope(store, "ops"),
          store
          |> Wardrik.Store.scope("ops")
          |> Wardrik.Store.scope("night")
        ]

        backends =
          for scope <- scopes do
            {:ok, %{state: backend}} = Durable.init_backend(store: scope)
            backend
          end

        for {backend, n} <- Enum.with_index(backends) do
          save(backend, "scoped/asleep", Meta.put_status(%Meta{}, :stopped_permanent))
          save(backend, "scoped/awake#{n}", Meta.put_status(%Meta{}, :running))
        end

        assert Enum.map(backends, &list_awake(&1, "scoped/")) ==
                 [["scoped/awake0"], ["scoped/awake1"], ["scoped/awake2"]]
      end

      defp explain(call) do
        %{rows: lines} = SQL.query!(TestRepo, "EXPLAIN EXECUTE #{call}")
        Enum.join(lines, "\n")
      end

      defp save(backend, key, meta) do
        stored = %StoredState{vsn: 1, state: %{}, meta: meta}
        {:ok, _object} = Durable.put_object(backend, key, stored, [])
      end

      defp list_awake(backend, prefix) do
        backend
        |> Durable.list_all_objects_stream(prefix, include_objects: true)
        |> Enum.map(& &1.key)
      end
    end
  end
end
