defmodule Wardrik.Suggestion do
  @moduledoc """
  An idea for helping someone, which an agent or a person suggests. It holds what would change,
  why it would help, and whether someone accepted it.

  `Wardrik.Suggestions` lists, accepts and declines them.
  [Operations](https://hexdocs.pm/wardrik/operations.html) introduces the operations that a
  suggestion runs.

    * `:owner` - your app's name for who the suggestion is for.
    * `:name` - the suggestion's name, which stays the same while the idea stays the same.
    * `:made_by` - the ID of the agent that made the suggestion, or the principal who made it.
    * `:title` - the idea in one plain sentence.
    * `:reason` - why the idea would help, with the evidence.
    * `:steps` - the operations that accepting the suggestion runs, in order, each a map with
      `"operation"` and `"input"`.
    * `:status` - `:open` until someone accepts or declines the suggestion, then `:accepted`,
      `:declined`, or `:failed` when a step failed.
    * `:note` - why the suggestion was declined, in the person's words, or why a step failed.
    * `:made_at`, `:decided_at` - when the suggestion was made, and accepted or declined.
    * `:decided_by` - who accepted or declined the suggestion.
  """

  use Wardrik.Type,
    schema: ["suggestion"],
    fields: [
      owner: "owner",
      name: "name",
      made_by: "made_by",
      title: "title",
      reason: "reason",
      steps: "steps",
      status: {"status", [:open, :accepted, :declined, :failed]},
      note: "note",
      made_at: {"made_at", :datetime},
      decided_at: {"decided_at", :datetime},
      decided_by: "decided_by"
    ]
end
