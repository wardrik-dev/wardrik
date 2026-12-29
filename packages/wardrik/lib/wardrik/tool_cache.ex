defmodule Wardrik.ToolCache do
  @moduledoc """
  Keeps large tool data that every agent reads, such as an MCP server's tools or an HTTP API's
  description, in one copy that every process shares.

  [MCP servers](servers.md) introduces MCP servers, which agents get many tools from.

      :ok = Wardrik.ToolCache.put({MyApp.MCP, "github"}, tools)
      tools = Wardrik.ToolCache.get({MyApp.MCP, "github"}, [])

  A process that reads a value, or holds it in a closure, doesn't copy it. Without this cache, each
  agent that uses a tool with thousands of definitions holds its own copy of them.

    * The value is kept in `:persistent_term`. Reading it is cheap, but each change makes the VM scan
      every process. Keep only large values that rarely change here.
    * Only the process that manages an entry changes it, so changes happen one at a time.
    * Putting the same value again changes nothing, and makes no scan.
    * Include the name of what the entry belongs to in its key, such as the `Wardrik.MCP` it's
      started under, so that several Wardrik instances on one node keep apart.
  """

  @doc "Keeps `value` under `key` for every process to share, in place of any value there."
  @spec put(term(), term()) :: :ok
  def put(key, value) do
    key
    |> wrap()
    |> :persistent_term.put(value)
  end

  @doc "Returns the value under `key`, or `default` if there's none."
  @spec get(term(), term()) :: term()
  def get(key, default \\ nil) do
    key
    |> wrap()
    |> :persistent_term.get(default)
  end

  @doc "Forgets the value under `key`. A key with no value is ignored."
  @spec delete(term()) :: :ok
  def delete(key) do
    key
    |> wrap()
    |> :persistent_term.erase()

    :ok
  end

  defp wrap(key), do: {__MODULE__, key}
end
