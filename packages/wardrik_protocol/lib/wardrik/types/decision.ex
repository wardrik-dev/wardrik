defmodule Wardrik.Decision do
  @moduledoc """
  A decided call: its `id`, and its `decision`, `:approved` or `:rejected`.

  `Wardrik.Agent.approve/2` and `Wardrik.Agent.deny/2` return them.
  [Approvals](https://hexdocs.pm/wardrik/approvals.html) shows both.
  """

  use Wardrik.Type,
    schema: ["decided", "properties", "decisions", "items"],
    fields: [id: "id", decision: {"decision", [:approved, :rejected]}]
end
