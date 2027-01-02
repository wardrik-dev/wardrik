defmodule Wardrik.Store.TestRepo do
  @moduledoc "The repo `Wardrik.Store.Ecto`'s tests run on, over `DATABASE_URL`."
  use Ecto.Repo, otp_app: :wardrik, adapter: Ecto.Adapters.Postgres
end

defmodule Wardrik.Store.TestMigration do
  @moduledoc "Runs `Wardrik.Store.Ecto.Migration` in the tests."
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

defmodule Wardrik.Store.TestIndexMigration do
  @moduledoc "Runs version 3 of `Wardrik.Store.Ecto.Migration` in the tests."
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up, do: Wardrik.Store.Ecto.Migration.up(version: 3)
  def down, do: Wardrik.Store.Ecto.Migration.down(version: 3)
end

defmodule Wardrik.Store.TestScopedIndexMigration do
  @moduledoc "Runs version 4 of `Wardrik.Store.Ecto.Migration` in the tests."
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up, do: Wardrik.Store.Ecto.Migration.up(version: 4)
  def down, do: Wardrik.Store.Ecto.Migration.down(version: 4)
end
