defmodule Wardrik.KnowledgeFile do
  @moduledoc """
  Describes a document that several agents share: its path, its size and who wrote it last. The
  struct doesn't hold the document's content. `Wardrik.Knowledge` reads and saves them.

  [Agent files](https://hexdocs.pm/wardrik/files.html) introduces the files that agents read.

    * `:path` - its path, such as `"refunds.md"`.
    * `:version` - its version. `Wardrik.Knowledge.put/3` takes it to write over this version only.
    * `:bytes` - its size.
    * `:by` - who wrote it last, or whom the agent that wrote it works for.
    * `:at` - when it was last written.
    * `:labels` - labels of what an agent had read when it wrote the file, such as `"outside"`.
  """

  use Wardrik.Type,
    schema: ["knowledge_file"],
    fields: [
      path: "path",
      version: "version",
      bytes: "bytes",
      by: "by",
      at: {"at", :datetime},
      labels: "labels"
    ]
end
