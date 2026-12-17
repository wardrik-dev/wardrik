defmodule Wardrik.ToolCacheTest do
  use ExUnit.Case, async: true

  alias Wardrik.ToolCache

  setup context, do: %{key: {context.module, context.test}}

  test "shares a value with every process without copying it", %{key: key} do
    tools = Enum.map(1..1000, &%{"name" => "tool_#{&1}"})
    :ok = ToolCache.put(key, tools)

    task = Task.async(fn -> {ToolCache.get(key), :erlang.process_info(self(), :memory)} end)
    {shared, {:memory, memory}} = Task.await(task)

    assert shared == tools
    assert memory < :erts_debug.flat_size(tools) * :erlang.system_info(:wordsize)
  end

  test "returns the default where there's no value, and after it's deleted", %{key: key} do
    assert ToolCache.get(key) == nil
    assert ToolCache.get(key, []) == []

    :ok = ToolCache.put(key, [:tool])
    assert ToolCache.delete(key) == :ok
    assert ToolCache.get(key, []) == []
    assert ToolCache.delete(key) == :ok
  end

  test "keeps the values of different owners apart", %{key: key} do
    :ok = ToolCache.put({:one, key}, [:a])
    :ok = ToolCache.put({:two, key}, [:b])
    assert {ToolCache.get({:one, key}), ToolCache.get({:two, key})} == {[:a], [:b]}
    :ok = ToolCache.delete({:one, key})
    :ok = ToolCache.delete({:two, key})
  end
end
