defmodule Wardrik.MCP.Sources.Loader do
  @moduledoc false

  @behaviour Wardrik.Middleware

  alias Wardrik.Context
  alias Wardrik.MCP.Sources

  @impl Wardrik.Middleware
  def call(%Context{step: :generate, tools: tools} = context, next, opts) do
    mcp = Keyword.fetch!(opts, :mcp)
    next.(%{context | tools: Enum.flat_map(tools, &refresh(&1, mcp))})
  end

  def call(context, next, _opts), do: next.(context)

  defp refresh(%{group: nil} = tool, mcp) do
    case Sources.key(tool) do
      nil -> [tool]
      key -> Sources.read_tools(mcp, key)
    end
  end

  defp refresh(tool, _mcp), do: [tool]
end
