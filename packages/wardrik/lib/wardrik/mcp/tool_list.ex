defmodule Wardrik.MCP.ToolList do
  @moduledoc false

  alias Wardrik.MCP.Server
  alias Wardrik.MCP.Tool

  @doc """
  Builds the tools that `server` listed, for every process to share.

  They are kept in `:persistent_term`, so a process that reads them, or gets them in a closure, doesn't
  copy them. A change makes the VM scan every process, so only the process that manages the server calls
  this. The same tools again change nothing.
  """
  @spec put(Server.t(), [map()]) :: :ok
  def put(%Server{mcp: mcp, name: name} = server, definitions) do
    tools = Tool.build_offered(server, definitions)

    mcp
    |> key(name)
    |> :persistent_term.put(tools)
  end

  @doc "Returns the tools of the server `name`, or `nil` if it hasn't listed any."
  @spec get(atom(), String.t()) :: [Wardrik.Tool.t()] | nil
  def get(mcp, name) do
    mcp
    |> key(name)
    |> :persistent_term.get(nil)
  end

  @doc "Forgets the tools of the server `name`."
  @spec delete(atom(), String.t()) :: :ok
  def delete(mcp, name) do
    mcp
    |> key(name)
    |> :persistent_term.erase()

    :ok
  end

  defp key(mcp, name), do: {__MODULE__, mcp, name}
end
