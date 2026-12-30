defmodule Wardrik.MemoryHit do
  @moduledoc """
  One result of a search in an agent's files: the file, and the passage in it that answers the
  search best.

  `Wardrik.Agent.memory_search/3` returns them. A workspace is an agent's own tree of files: see
  [Agent files](https://hexdocs.pm/wardrik/files.html).

      {:ok, hits} = Wardrik.Agent.memory_search(scope, "agt_1", query: "pumpkin loaf launch")
      #=> {:ok, [%Wardrik.MemoryHit{path: "notes/launches.md", line: 12, excerpt: "...", ...}]}

    * `:path` - its path in the workspace.
    * `:line` - the line its best passage starts on.
    * `:excerpt` - its best passage, cut to 600 bytes.
    * `:at` - when it was last written.
    * `:score` - how well it answers the query. Only the order means anything.
  """

  use Wardrik.Type,
    schema: ["memory_hits", "properties", "hits", "items"],
    fields: [
      path: "path",
      line: "line",
      excerpt: "excerpt",
      at: {"at", :datetime},
      score: "score"
    ]
end
