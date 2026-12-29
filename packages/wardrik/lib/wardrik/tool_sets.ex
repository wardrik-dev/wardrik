defmodule Wardrik.ToolSets do
  @moduledoc """
  Names that stand for several `tools` entries. Give them to Wardrik's `:tool_sets` option. A
  definition that lists a set's name gets every entry in the set.

  [Define agents](definitions.md) shows how a definition lists its tools.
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
