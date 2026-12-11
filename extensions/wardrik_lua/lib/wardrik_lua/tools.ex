defmodule WardrikLua.Tools do
  @moduledoc """
  The agent's tools as Lua functions, in the table `tools`.

      local file = tools.read_file{path = "notes.md"}

    * Each call runs through `WardrikCore.call_tool/2`, so the agent's policy decides it as it
      decides the model's calls, and the run's limits count it.
    * A call answers the value its tool answered, decoded from JSON, or raises its error. Catch
      an error with `pcall`.
    * Later calls see the labels of what earlier calls answered, as they would in the turn.
  """

  alias Wardrik.Context
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias WardrikLua.Sandbox

  @enforce_keys [:context, :table, :max_calls, :reach]
  defstruct @enforce_keys

  @typedoc """
  One run's calls: the turn's context, the table that keeps what they answered and measured, how
  many it may make, and whether it reaches `:all` the agent's tools or only `:read_only` ones.
  """
  @type t() :: %__MODULE__{
          context: Context.t(),
          table: :ets.table(),
          max_calls: pos_integer() | :infinity,
          reach: :all | :read_only
        }

  @doc "Returns a fresh record of calls for a run in `context`."
  @spec new(Context.t(), keyword()) :: t()
  def new(%Context{} = context, opts) do
    %__MODULE__{
      context: context,
      table: :ets.new(__MODULE__, [:public, :ordered_set]),
      max_calls: Keyword.fetch!(opts, :max_calls),
      reach: Keyword.fetch!(opts, :reach)
    }
  end

  @doc "Puts each tool `calls` may reach in `lua`'s `tools` table."
  @spec install(Lua.t(), t()) :: Lua.t()
  def install(lua, %__MODULE__{context: context} = calls) do
    context
    |> reachable(calls.reach)
    |> Enum.reduce(Lua.set!(lua, [:tools], []), fn tool, lua ->
      Lua.set!(lua, [:tools, tool.name], &call(tool.name, &1, &2, calls))
    end)
  end

  @doc "Returns the tool result messages of the calls made, in order."
  @spec messages(t()) :: [ReqLLM.Message.t()]
  def messages(%__MODULE__{table: table}),
    do: for({{:message, _n}, message} <- :ets.tab2list(table), do: message)

  @doc "Returns what the calls made measured, added up."
  @spec total(t()) :: map()
  def total(%__MODULE__{table: table}) do
    for {{:measured, _n}, measured} <- :ets.tab2list(table), reduce: %{} do
      total -> Map.merge(total, measured, fn _key, held, more -> held + more end)
    end
  end

  @doc "Forgets the calls made."
  @spec delete(t()) :: :ok
  def delete(%__MODULE__{table: table}) do
    true = :ets.delete(table)
    :ok
  end

  defp reachable(%Context{tools: tools} = context, reach) do
    calling = calling(context)
    Enum.filter(tools, &(&1.name != calling and reaches?(&1, reach)))
  end

  defp reaches?(_tool, :all), do: true
  defp reaches?(tool, :read_only), do: Tool.annotation(tool, :read_only) == true

  defp calling(%Context{step: {:tool_call, %ToolCall{name: name}}}), do: name
  defp calling(_context), do: nil

  defp call(name, args, lua, calls) do
    n = :ets.update_counter(calls.table, :calls, 1, {:calls, 0})

    with :ok <- within(n, calls.max_calls),
         {:ok, arguments} <- arguments(lua, args) do
      run(%ToolCall{id: id(calls.context, n), name: name, arguments: arguments}, n, lua, calls)
    else
      {:error, message} -> {:error, message, lua}
    end
  end

  defp within(n, max) when n <= max, do: :ok

  defp within(_n, max),
    do: {:error, "this run reached its limit of #{max} tool calls"}

  defp arguments(_lua, []), do: {:ok, %{}}

  defp arguments(lua, [table]) do
    decoded =
      lua
      |> Lua.decode!(table)
      |> Sandbox.decode()

    case decoded do
      arguments when is_map(arguments) ->
        {:ok, arguments}

      [] ->
        {:ok, %{}}

      _list ->
        {:error, ~s(give a tool one table of named arguments, as tools.read_file{path = "a.md"})}
    end
  end

  defp arguments(_lua, _args),
    do: {:error, ~s(give a tool one table of named arguments, as tools.read_file{path = "a.md"})}

  defp id(%Context{step: {:tool_call, %ToolCall{id: id}}}, n), do: "#{id}.#{n}"
  defp id(_context, n), do: "lua.#{n}"

  defp run(call, n, lua, calls) do
    seen = %{calls.context | messages: calls.context.messages ++ messages(calls)}
    {tag, message, measured} = WardrikCore.call_tool(seen, call)
    true = :ets.insert(calls.table, [{{:message, n}, message}, {{:measured, n}, measured}])
    answer(tag, read(message), lua)
  end

  defp read(%ReqLLM.Message{content: content}) do
    text = Enum.map_join(content, &(&1.text || ""))

    case JSON.decode(text) do
      {:ok, value} -> value
      {:error, _not_json} -> text
    end
  end

  defp answer(:ok, value, lua) do
    {encoded, lua} = Lua.encode!(lua, value)
    {[encoded], lua}
  end

  defp answer(:error, %{"error" => message}, lua), do: {:error, message, lua}
  defp answer(:error, text, lua) when is_binary(text), do: {:error, text, lua}
  defp answer(:error, value, lua), do: {:error, JSON.encode!(value), lua}
end
