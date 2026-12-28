if System.get_env("DATABASE_URL") do
  defmodule Wardrik.Store.EctoTest do
    use ExUnit.Case, async: true
    use Wardrik.Store.Conformance
    use Wardrik.Store.LastConformance
    use Wardrik.Store.DurableConformance
    use Wardrik.Store.DurablePagesConformance

    alias Ecto.Adapters.SQL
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
      migrations = [{1, Wardrik.Store.TestMigration}]
      Ecto.Migrator.run(TestRepo, migrations, :down, all: true, log: false)

      {:ignore, missing} =
        ExUnit.CaptureLog.with_log(fn -> Wardrik.Store.Ecto.start_link(TestRepo) end)

      Ecto.Migrator.run(TestRepo, migrations, :up, all: true, log: false)

      store = Wardrik.Store.Ecto.new(repo: TestRepo)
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
          "SELECT name FROM pg_prepared_statements WHERE statement LIKE '%key >= $1 AND key < $2 ORDER BY key'"
        )

      for [name] <- rows do
        %{rows: lines} = SQL.query!(TestRepo, "EXPLAIN EXECUTE #{name}('a', 'b')")
        Enum.join(lines, "\n")
      end
    end

    test "has no migration past the versions it knows" do
      assert_raise ArgumentError, ~r/no version 3/, fn ->
        Wardrik.Store.Ecto.Migration.up(version: 3)
      end
    end
  end
end
