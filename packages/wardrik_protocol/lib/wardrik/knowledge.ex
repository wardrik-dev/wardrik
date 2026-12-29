defmodule Wardrik.Knowledge do
  @moduledoc """
  Operations on the knowledge an owner shares with agents: conventions and documents.

  Agents read shared files in addition to their own workspace: see [Agent
  files](https://hexdocs.pm/wardrik/files.html). An owner is a user, a team or anything else that
  your app names: see [Who may do what](https://hexdocs.pm/wardrik/access.html).

      Wardrik.Knowledge.put(scope, "acme",
        path: "AGENTS.md",
        content: "Never email a customer without approval."
      )

      Wardrik.Knowledge.search(scope, "acme", query: "refund window")
      #=> {:ok, [%Wardrik.MemoryHit{path: "refunds.md", line: 3, excerpt: "...", ...}]}

    * Agents read `AGENTS.md` before every turn, so it's at most 4 KiB. They search the other files.
    * Your resolver names the owners whose knowledge each agent gets.
    * Your authorizer decides `knowledge.read`, `knowledge.put` and `knowledge.delete` on
      `{:knowledge, owner}`.
  """

  use Wardrik.Operations.Functions, prefix: "knowledge"
end
