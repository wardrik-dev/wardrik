defmodule Wardrik.MCP.Sources do
  @moduledoc false

  @behaviour Wardrik.Capability

  alias Wardrik.MCP.Capability
  alias Wardrik.MCP.Servers
  alias Wardrik.Tool

  @impl Wardrik.Capability
  def tools(context, opts) do
    mcp = Keyword.fetch!(opts, :mcp)
    for key <- list_keys(context, opts), tool <- read_tools(mcp, key), do: tool
  end

  @doc "Returns the read-only tools of the source `key`, which is its `Wardrik.MCP` name."
  @spec read_tools(atom(), String.t()) :: [Tool.t()]
  def read_tools(mcp, key) do
    for tool <- Servers.tools(mcp, key),
        Tool.annotation(tool, :read_only) == true,
        do: Tool.put_private(tool, __MODULE__, key)
  end

  @doc "Returns the `Wardrik.MCP` name of the source that `tool` came from, or `nil`."
  @spec key(Tool.t()) :: String.t() | nil
  def key(tool), do: Tool.get_private(tool, __MODULE__)

  defp list_keys(context, opts) do
    mcp = Keyword.fetch!(opts, :mcp)
    keys = for {key, %{knowledge: true}} <- Servers.all(mcp), do: key
    if keys == [] or opts[:all], do: [], else: select(context, keys, opts)
  end

  defp select(context, keys, opts) do
    for {name, key} <- Capability.reach(context.agent_id, opts),
        key in keys,
        name not in Keyword.get(opts, :names, []),
        do: key
  end
end
