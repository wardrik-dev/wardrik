defmodule Wardrik.MCP.Loader do
  @moduledoc false

  @behaviour Wardrik.Middleware

  alias Wardrik.Context
  alias Wardrik.MCP.Servers
  alias Wardrik.MCP.Tool

  @impl Wardrik.Middleware
  def call(%Context{step: :generate, tools: tools} = context, next, opts) do
    mcp = Keyword.fetch!(opts, :mcp)
    next.(%{context | tools: Enum.flat_map(tools, &load(&1, mcp))})
  end

  def call(context, next, _opts), do: next.(context)

  defp load(tool, mcp) do
    case Tool.connects_to(tool) do
      nil -> [tool]
      server -> Servers.tools(mcp, server)
    end
  end
end
