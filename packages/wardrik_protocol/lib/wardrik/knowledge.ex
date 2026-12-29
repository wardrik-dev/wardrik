defmodule Wardrik.Knowledge do
  @moduledoc """
  Saves documents that several agents share, such as a team's refund rules. An agent can read them
  in addition to its own files.

  Use it for the page of your app where a team writes what all of its agents should know. The
  owner in each call is a user, a team or anything else that your app names. [Who may do
  what](https://hexdocs.pm/wardrik/access.html) introduces owners. [Agent
  files](https://hexdocs.pm/wardrik/files.html) shows how agents read shared documents.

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
