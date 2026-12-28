defmodule WardrikLua.Run do
  @moduledoc """
  One run of `run_lua`: the turn's context, its settings, and what the run read and measured.

  An ETS table keeps what it read, so it outlives an error in the code.
  """

  alias Wardrik.Context
  alias Wardrik.ToolCall
  alias WardrikLua.Sandbox.Limits

  @enforce_keys [:context, :table, :limits, :reach, :library]
  defstruct @enforce_keys

  @typedoc """
  The turn's context, the table that keeps what the run read, its limits, whether its code
  reaches `:all` the agent's tools or only `:read_only` ones, and the library it loads scripts
  from, if any.
  """
  @type t() :: %__MODULE__{
          context: Context.t(),
          table: :ets.table(),
          limits: Limits.t(),
          reach: :all | :read_only,
          library: {module(), term()} | nil
        }

  @doc "Returns a fresh run in `context`, with `:limits`, `:reach` and `:library`."
  @spec new(Context.t(), keyword()) :: t()
  def new(%Context{} = context, opts) do
    %__MODULE__{
      context: context,
      table: :ets.new(__MODULE__, [:public, :ordered_set]),
      limits: Keyword.fetch!(opts, :limits),
      reach: Keyword.fetch!(opts, :reach),
      library: Keyword.fetch!(opts, :library)
    }
  end

  @doc "Counts one more tool call, and returns how many the run has made."
  @spec count_call(t()) :: pos_integer()
  def count_call(%__MODULE__{table: table}),
    do: :ets.update_counter(table, :calls, 1, {:calls, 0})

  @doc "Returns a fresh id for something the run does, under the call to `run_lua`."
  @spec next_id(t()) :: String.t()
  def next_id(%__MODULE__{context: context, table: table}) do
    n = :ets.update_counter(table, :ids, 1, {:ids, 0})
    parent = parent_id(context)
    "#{parent}.#{n}"
  end

  @doc "Keeps a tool result message the run read, and what reading it measured."
  @spec keep(t(), ReqLLM.Message.t(), map()) :: :ok
  def keep(%__MODULE__{table: table}, message, measured \\ %{}) do
    n = :ets.update_counter(table, :kept, 1, {:kept, 0})
    true = :ets.insert(table, [{{:message, n}, message}, {{:measured, n}, measured}])
    :ok
  end

  @doc "Returns the messages the run read, in order."
  @spec messages(t()) :: [ReqLLM.Message.t()]
  def messages(%__MODULE__{table: table}),
    do: for({{:message, _n}, message} <- :ets.tab2list(table), do: message)

  @doc "Returns the turn's context with what the run has read so far. The run's next call sees this context."
  @spec context_so_far(t()) :: Context.t()
  def context_so_far(%__MODULE__{context: context} = run),
    do: %{context | messages: context.messages ++ messages(run)}

  @doc "Returns what the run measured, added up."
  @spec total(t()) :: map()
  def total(%__MODULE__{table: table}) do
    for {{:measured, _n}, measured} <- :ets.tab2list(table), reduce: %{} do
      total -> Map.merge(total, measured, fn _key, held, more -> held + more end)
    end
  end

  @doc "Forgets the run."
  @spec delete(t()) :: :ok
  def delete(%__MODULE__{table: table}) do
    true = :ets.delete(table)
    :ok
  end

  defp parent_id(%Context{step: {:tool_call, %ToolCall{id: id}}}), do: id
  defp parent_id(_context), do: "lua"
end
