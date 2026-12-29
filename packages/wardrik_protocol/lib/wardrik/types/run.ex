defmodule Wardrik.Run do
  @moduledoc """
  One run of an agent: its conversation, the triggers that started it, how it ended, how long it
  took, and what it used and cost.

  A run is the work that an agent does to answer. `Wardrik.Agent.runs/2` returns them, and [Talk
  to agents](https://hexdocs.pm/wardrik/talking.html) introduces them.
  """

  use Wardrik.Type,
    schema: ["runs", "properties", "runs", "items"],
    fields: [
      id: "id",
      status: {"status", [:running, :completed, :failed, :cancelled, :waiting]},
      model: "model",
      source: "source",
      conversation: "conversation",
      triggers: "triggers",
      error: "error",
      started_at: {"started_at", :datetime},
      finished_at: {"finished_at", :datetime},
      duration_ms: "duration_ms",
      tool_calls: "tool_calls",
      tool_errors: "tool_errors",
      input_tokens: "input_tokens",
      output_tokens: "output_tokens",
      cost_micro_usd: "cost_micro_usd"
    ]
end
