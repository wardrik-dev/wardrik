defmodule Wardrik.Decision do
  @moduledoc """
  The answer that a person gave to a call that waited for them. `id` is the call's ID, and
  `decision` is `:approved` or `:rejected`.

  `Wardrik.Agent.approve/2` and `Wardrik.Agent.deny/2` return them.
  [Approvals](https://hexdocs.pm/wardrik/approvals.html) shows both.
  """

  use Wardrik.Type,
    schema: ["decided", "properties", "decisions", "items"],
    fields: [id: "id", decision: {"decision", [:approved, :rejected]}]
end
