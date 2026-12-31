if Code.ensure_loaded?(Ecto.Adapters.SQL) do
  defmodule Wardrik.Store.Ecto.AwakeIndex do
    @moduledoc """
    The Postgres index of the saved agents that aren't asleep.

    Every 30 seconds, each node lists the saved agents to find the ones that it should start again,
    such as the agents of a node that died. An agent that sleeps is never started this way. The
    index leaves sleeping agents out, so the listing takes as long as the deployment has agents
    awake, however many it has saved.

    The index holds a row unless the row says that its agent sleeps. DurableServer saves that
    status inside `meta`, which is an Erlang term in Base64. The index's condition looks for the
    Base64 text of the status `stopped_permanent`. The same bytes have three Base64 forms, which
    depend on where in the term they start, so the condition looks for all three. A row whose `meta`
    is missing or can't be read stays in the index.

    A `Wardrik.Store.Ecto` store with a `:url` builds the index in the background when it starts, so
    a large table doesn't delay the start. If the build is interrupted, the next start builds the
    index again. With a `:repo`, version 3 of `Wardrik.Store.Ecto.Migration` builds it. Until the
    index is there, the listing reads every saved agent's key.
    """

    use Task, restart: :temporary

    alias Ecto.Adapters.SQL

    @index "wardrik_store_awake"
    @asleep Enum.join(
              [
                "dwZzdGF0dXN3EXN0b3BwZWRfcGVybWFuZW50",
                "cGc3RhdHVzdxFzdG9wcGVkX3Blcm1hbmVud",
                "3BnN0YXR1c3cRc3RvcHBlZF9wZXJtYW5lbn"
              ],
              "|"
            )
    @condition "key >= 'durable:' AND key < 'durable;' AND " <>
                 "((value #>> '{value,meta}') ~ '#{@asleep}') IS NOT TRUE"
    @drop "DROP INDEX CONCURRENTLY IF EXISTS #{@index}"
    @create "CREATE INDEX CONCURRENTLY #{@index} ON wardrik_store (key) WHERE #{@condition}"

    @doc "Starts a task that builds the index in `repo`, unless the index is there."
    @spec start_link(module()) :: {:ok, pid()}
    def start_link(repo), do: Task.start_link(__MODULE__, :build, [repo])

    @doc """
    Builds the index in `repo`, unless the index is there or another node is building it. Agents
    can be saved meanwhile.
    """
    @spec build(module()) :: :ok
    def build(repo) do
      repo.checkout(
        fn ->
          repo
          |> lock()
          |> build(repo)
        end,
        timeout: :infinity
      )
    end

    defp build(false, _repo), do: :ok

    defp build(true, repo) do
      if not built?(repo), do: Enum.each(list_up(), &run(repo, &1))
      :ok
    after
      run(repo, "SELECT pg_advisory_unlock(hashtext('#{@index}'))")
    end

    defp lock(repo) do
      %{rows: [[locked]]} = run(repo, "SELECT pg_try_advisory_lock(hashtext('#{@index}'))")
      locked
    end

    defp run(repo, statement), do: SQL.query!(repo, statement, [], timeout: :infinity)

    @doc "Returns whether `repo` has the whole index."
    @spec built?(module()) :: boolean()
    def built?(repo) do
      statement =
        "SELECT EXISTS (SELECT FROM pg_index WHERE indexrelid = to_regclass('#{@index}') AND indisvalid)"

      %{rows: [[built]]} = SQL.query!(repo, statement, [], cache_statement: "#{@index}_built")
      built
    end

    @doc "Returns the SQL condition of the index. A query uses the index only if it repeats this."
    @spec condition() :: String.t()
    def condition, do: @condition

    @doc "Returns the statements that build the index. They can't run in a transaction."
    @spec list_up() :: [String.t()]
    def list_up, do: [@drop, @create]

    @doc "Returns the statements that remove the index. They can't run in a transaction."
    @spec list_down() :: [String.t()]
    def list_down, do: [@drop]
  end
end
