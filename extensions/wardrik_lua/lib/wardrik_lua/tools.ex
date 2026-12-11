defmodule WardrikLua.Tools do
  @moduledoc """
  The agent's tools as Lua functions, in the table `tools`.

      local file = tools.read_file{path = "notes.md"}

    * Each call runs through `WardrikCore.call_tool/2`, so the agent's policy decides it as it
      decides the model's calls, and the run's limits count it.
    * A call answers the value its tool answered, decoded from JSON, or raises its error. Catch
      an error with `pcall`.
    * Later calls see the labels of what the run read before them, as they would in the turn.
  """

  alias Wardrik.Context
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias WardrikLua.Run
  alias WardrikLua.Sandbox

  @doc "Puts each tool `run` may reach in `lua`'s `tools` table."
  @spec install(Lua.t(), Run.t()) :: Lua.t()
  def install(lua, %Run{context: context} = run) do
    context
    |> reachable(run.reach)
    |> Enum.reduce(Lua.set!(lua, [:tools], []), fn tool, lua ->
      Lua.set!(lua, [:tools, tool.name], &call(tool.name, &1, &2, run))
    end)
  end

  defp reachable(%Context{tools: tools} = context, reach) do
    calling = calling(context)
    Enum.filter(tools, &(&1.name != calling and reaches?(&1, reach)))
  end

  defp reaches?(_tool, :all), do: true
  defp reaches?(tool, :read_only), do: Tool.annotation(tool, :read_only) == true

  defp calling(%Context{step: {:tool_call, %ToolCall{name: name}}}), do: name
  defp calling(_context), do: nil

  defp call(name, args, lua, run) do
    count = Run.count_call(run)

    with :ok <- within(count, run.limits.max_calls),
         {:ok, arguments} <- arguments(lua, args) do
      id = Run.next_id(run)
      execute(%ToolCall{id: id, name: name, arguments: arguments}, lua, run)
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

  defp execute(call, lua, run) do
    {tag, message, measured} =
      run
      |> Run.context_so_far()
      |> WardrikCore.call_tool(call)

    :ok = Run.keep(run, message, measured)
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
