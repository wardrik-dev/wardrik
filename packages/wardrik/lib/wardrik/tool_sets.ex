defmodule Wardrik.ToolSets do
  @moduledoc """
  Gives a name to a list of tools, so that several agents can share the list. For example, the set
  `support` can stand for the tools that look up orders, read the help pages and send refunds.

  Put your sets in Wardrik's `:tool_sets` option. An agent whose definition lists the set's name
  in `tools` gets every tool in the set. When you add a tool to the set, every agent that uses the
  set gets it. [Define agents](definitions.md) shows how a definition lists its tools.
  """

  @doc """
  Returns `tools` with each name in `sets` replaced by the set's entries. Other entries stay as
  they are.

      iex> Wardrik.ToolSets.expand(%{"kit" => ["files", "help"]}, ["kit", "web_search"])
      ["files", "help", "web_search"]
  """
  @spec expand(%{String.t() => [String.t()]}, [String.t()]) :: [String.t()]
  def expand(sets, tools), do: Enum.flat_map(tools, &Map.get(sets, &1, [&1]))
end
