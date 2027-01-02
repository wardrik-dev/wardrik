if Code.ensure_loaded?(Ecto.Adapters.SQL) do
  defmodule Wardrik.Store.Ecto.AwakeIndex do
    @moduledoc """
    The Postgres indexes of the saved agents that aren't asleep.

    Every 30 seconds, each node lists the saved agents to find the ones that it should start again,
    such as the agents of a node that died. An agent that sleeps is never started this way. The
    indexes leave sleeping agents out, so the listing takes as long as the deployment has agents
    awake, however many it has saved.

    There are two indexes, and both leave sleeping agents out in the same way:

      * `wardrik_store_awake` holds the agents of a store without a scope.
      * `wardrik_store_scoped_awake` holds the agents of every store that `Wardrik.Store.scope/3`
        returned. One index serves all the scopes, because a listing reads only the range of keys
        that its scope has.

    An index holds a row unless the row says that its agent sleeps. DurableServer saves that
    status inside `meta`, which is an Erlang term in Base64. Each index's condition looks for the
    Base64 text of the status `stopped_permanent`. The same bytes have three Base64 forms, which
    depend on where in the term they start, so the condition looks for all three. A row whose `meta`
    is missing or can't be read stays in the index.

    A `Wardrik.Store.Ecto` store with a `:url` builds the indexes in the background when it starts,
    so a large table doesn't delay the start. If a build is interrupted, the next start builds the
    index again. With a `:repo`, versions 3 and 4 of `Wardrik.Store.Ecto.Migration` build them. Until
    its index is there, a listing reads every saved agent's key.
    """

    use Task, restart: :temporary

    alias Ecto.Adapters.SQL

    @enforce_keys [:name, :condition]
    defstruct @enforce_keys

    @type t() :: %__MODULE__{name: String.t(), condition: String.t()}

    @asleep Enum.join(
              [
                "dwZzdGF0dXN3EXN0b3BwZWRfcGVybWFuZW50",
                "cGc3RhdHVzdxFzdG9wcGVkX3Blcm1hbmVud",
                "3BnN0YXR1c3cRc3RvcHBlZF9wZXJtYW5lbn"
              ],
              "|"
            )
    @awake "((value #>> '{value,meta}') ~ '#{@asleep}') IS NOT TRUE"
    @scoped_path ~r{^[^:]*/durable:}

    @doc "Returns the index of the agents in a store without a scope."
    @spec define_unscoped() :: t()
    def define_unscoped do
      %__MODULE__{
        name: "wardrik_store_awake",
        condition: "key >= 'durable:' AND key < 'durable;' AND #{@awake}"
      }
    end

    @doc "Returns the index of the agents in every scope of the store."
    @spec define_scoped() :: t()
    def define_scoped do
      %__MODULE__{
        name: "wardrik_store_scoped_awake",
        condition: "split_part(key, ':', 1) LIKE '%/durable' AND #{@awake}"
      }
    end

    @doc "Returns the index that holds the agents whose keys start with `prefix`, or `nil`."
    @spec find(String.t()) :: t() | nil
    def find("durable:" <> _rest), do: define_unscoped()
    def find(prefix), do: if(Regex.match?(@scoped_path, prefix), do: define_scoped())

    @doc "Starts a task that builds the indexes in `repo`, unless they are there."
    @spec start_link(module()) :: {:ok, pid()}
    def start_link(repo), do: Task.start_link(__MODULE__, :build, [repo])

    @doc """
    Builds each index in `repo`, unless the index is there or another node is building it. Agents
    can be saved meanwhile.
    """
    @spec build(module()) :: :ok
    def build(repo) do
      repo.checkout(
        fn -> Enum.each([define_unscoped(), define_scoped()], &build_one(&1, repo)) end,
        timeout: :infinity
      )
    end

    defp build_one(index, repo) do
      index
      |> lock(repo)
      |> build_locked(index, repo)
    end

    defp build_locked(false, _index, _repo), do: :ok

    defp build_locked(true, index, repo) do
      if not built?(index, repo) do
        index
        |> list_up()
        |> Enum.each(&run(repo, &1))
      end

      :ok
    after
      run(repo, "SELECT pg_advisory_unlock(hashtext('#{index.name}'))")
    end

    defp lock(index, repo) do
      %{rows: [[locked]]} =
        run(repo, "SELECT pg_try_advisory_lock(hashtext('#{index.name}'))")

      locked
    end

    defp run(repo, statement), do: SQL.query!(repo, statement, [], timeout: :infinity)

    @doc "Returns whether `repo` has the whole of `index`."
    @spec built?(t(), module()) :: boolean()
    def built?(%__MODULE__{name: name}, repo) do
      statement =
        "SELECT EXISTS (SELECT FROM pg_index WHERE indexrelid = to_regclass('#{name}') AND indisvalid)"

      %{rows: [[built]]} = SQL.query!(repo, statement, [], cache_statement: "#{name}_built")
      built
    end

    @doc """
    Lists the keys from `from` up to `to` that `index` holds, with their versions. The query repeats
    the index's condition, because Postgres uses a partial index only for a query that does.
    """
    @spec list_versions(t(), module(), from: String.t(), to: String.t()) ::
            [{String.t(), integer()}]
    def list_versions(%__MODULE__{name: name, condition: condition}, repo, range) do
      statement =
        "SELECT key, vsn FROM wardrik_store WHERE #{condition} AND key >= $1 AND key < $2 ORDER BY key"

      args = [Keyword.fetch!(range, :from), Keyword.fetch!(range, :to)]
      %{rows: rows} = SQL.query!(repo, statement, args, cache_statement: "#{name}_versions")
      for [key, vsn] <- rows, do: {key, vsn}
    end

    @doc "Returns the statements that build `index`. They can't run in a transaction."
    @spec list_up(t()) :: [String.t()]
    def list_up(%__MODULE__{name: name, condition: condition} = index) do
      list_down(index) ++
        ["CREATE INDEX CONCURRENTLY #{name} ON wardrik_store (key) WHERE #{condition}"]
    end

    @doc "Returns the statements that remove `index`. They can't run in a transaction."
    @spec list_down(t()) :: [String.t()]
    def list_down(%__MODULE__{name: name}), do: ["DROP INDEX CONCURRENTLY IF EXISTS #{name}"]
  end
end
