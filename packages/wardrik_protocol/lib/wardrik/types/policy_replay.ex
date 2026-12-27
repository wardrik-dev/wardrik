defmodule Wardrik.PolicyReplay do
  @moduledoc """
  What an edited policy would decide about an agent's recorded tool calls: the `changed` calls,
  how many are `unchanged`, the `unanswered` calls that need a judge's answer the log doesn't
  have, and how many calls were `skipped` because an earlier release recorded them.
  """

  use Wardrik.Type,
    schema: ["policy_replayed"],
    fields: [
      changed: {"changed", [Wardrik.PolicyReplay.Change]},
      unchanged: "unchanged",
      unanswered: {"unanswered", [Wardrik.PolicyReplay.Call]},
      skipped: "skipped"
    ]
end

defmodule Wardrik.PolicyReplay.Change do
  @moduledoc """
  A recorded tool call whose effect an edited policy would change: the `decision` it had, and the
  `replayed` decision.
  """

  use Wardrik.Type,
    schema: ["policy_replayed", "properties", "changed", "items"],
    fields: [
      tool: "tool",
      call_id: "call_id",
      time: {"time", :datetime},
      decision: {"decision", Wardrik.PolicyDecision},
      replayed: {"replayed", Wardrik.PolicyDecision},
      truncated: "truncated"
    ]
end

defmodule Wardrik.PolicyReplay.Call do
  @moduledoc "A recorded tool call, with the `decision` it had."

  use Wardrik.Type,
    schema: ["policy_replayed", "properties", "unanswered", "items"],
    fields: [
      tool: "tool",
      call_id: "call_id",
      time: {"time", :datetime},
      decision: {"decision", Wardrik.PolicyDecision},
      truncated: "truncated"
    ]
end

defmodule Wardrik.PolicyDecision do
  @moduledoc "What a policy decided about a tool call, and why."

  use Wardrik.Type,
    schema: ["defs", "$defs", "decision"],
    fields: [
      effect: {"effect", [:allow, :ask, :deny]},
      cause: {"cause", [:rule, :no_rule, :judge, :label]},
      message: "message",
      rule: "rule",
      app_rule: "app_rule",
      policy: "policy"
    ]
end
