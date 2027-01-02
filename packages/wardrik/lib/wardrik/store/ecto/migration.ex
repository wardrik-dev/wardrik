if Code.ensure_loaded?(Ecto.Migration) do
  defmodule Wardrik.Store.Ecto.Migration do
    @moduledoc """
    Creates the table `Wardrik.Store.Ecto` keeps keys in.

    [Storage](storage.md) shows the migration.

        defmodule MyApp.Repo.Migrations.AddWardrikStore do
          use Ecto.Migration

          def up do
            Wardrik.Store.Ecto.Migration.up(version: 1)
            Wardrik.Store.Ecto.Migration.up(version: 2)
          end

          def down do
            Wardrik.Store.Ecto.Migration.down(version: 2)
            Wardrik.Store.Ecto.Migration.down(version: 1)
          end
        end

        defmodule MyApp.Repo.Migrations.IndexAwakeAgents do
          use Ecto.Migration

          @disable_ddl_transaction true
          @disable_migration_lock true

          def up, do: Wardrik.Store.Ecto.Migration.up(version: 3)
          def down, do: Wardrik.Store.Ecto.Migration.down(version: 3)
        end

        defmodule MyApp.Repo.Migrations.IndexScopedAwakeAgents do
          use Ecto.Migration

          @disable_ddl_transaction true
          @disable_migration_lock true

          def up, do: Wardrik.Store.Ecto.Migration.up(version: 4)
          def down, do: Wardrik.Store.Ecto.Migration.down(version: 4)
        end

    Each version runs once. When a release adds a version, add a migration that runs it.

      * 1 - creates the table.
      * 2 - keeps values as `jsonb`. Fails where the table holds values an earlier release wrote,
        which no release since reads.
      * 3 - builds the unscoped `Wardrik.Store.Ecto.AwakeIndex`, so finding the agents to start again
        stays fast with many saved agents. Agents can be saved while it builds. Postgres can't build
        an index that way in a transaction, so give this version a migration of its own that sets
        `@disable_ddl_transaction` and `@disable_migration_lock`.
      * 4 - builds the scoped `Wardrik.Store.Ecto.AwakeIndex`, which does the same for the agents in
        a store that `Wardrik.Store.scope/3` returned. Give it a migration of its own too. You need
        it only if you give a runtime a scoped store.
    """

    use Ecto.Migration

    alias Wardrik.Store.Ecto.AwakeIndex

    @versions [1, 2, 3, 4]

    @doc "Makes what `:version` changes. Raises `ArgumentError` for an unknown version."
    @spec up(keyword()) :: :ok
    def up(opts) do
      opts
      |> version()
      |> change_up()

      :ok
    end

    @doc "Undoes what `:version` changed. Raises `ArgumentError` for an unknown version."
    @spec down(keyword()) :: :ok
    def down(opts) do
      opts
      |> version()
      |> change_down()

      :ok
    end

    defp version(opts) do
      version = Keyword.fetch!(opts, :version)

      if version in @versions,
        do: version,
        else:
          raise(ArgumentError, "Wardrik.Store.Ecto.Migration has no version #{inspect(version)}")
    end

    defp change_up(1) do
      execute("""
      CREATE TABLE IF NOT EXISTS wardrik_store (
        key text COLLATE "C" PRIMARY KEY,
        value bytea NOT NULL,
        vsn bigint NOT NULL
      )
      """)
    end

    defp change_up(2) do
      alter_type(
        "bytea",
        "ALTER COLUMN value TYPE jsonb USING convert_from(value, 'UTF8')::jsonb"
      )
    end

    defp change_up(3) do
      AwakeIndex.define_unscoped()
      |> AwakeIndex.list_up()
      |> Enum.each(&execute/1)
    end

    defp change_up(4) do
      AwakeIndex.define_scoped()
      |> AwakeIndex.list_up()
      |> Enum.each(&execute/1)
    end

    defp change_down(1), do: execute("DROP TABLE IF EXISTS wardrik_store")

    defp change_down(2) do
      alter_type("jsonb", "ALTER COLUMN value TYPE bytea USING convert_to(value::text, 'UTF8')")
    end

    defp change_down(3) do
      AwakeIndex.define_unscoped()
      |> AwakeIndex.list_down()
      |> Enum.each(&execute/1)
    end

    defp change_down(4) do
      AwakeIndex.define_scoped()
      |> AwakeIndex.list_down()
      |> Enum.each(&execute/1)
    end

    # Alters the value column only where it has the type `from`, so a version runs once however
    # many repos run it over the table.
    defp alter_type(from, alteration) do
      execute("""
      DO $$
      BEGIN
        IF (SELECT data_type FROM information_schema.columns
            WHERE table_schema = current_schema()
              AND table_name = 'wardrik_store' AND column_name = 'value') = '#{from}' THEN
          ALTER TABLE wardrik_store #{alteration};
        END IF;
      END
      $$
      """)
    end
  end
end
