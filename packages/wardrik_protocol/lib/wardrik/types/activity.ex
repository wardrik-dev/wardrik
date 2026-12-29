defmodule Wardrik.Activity do
  @moduledoc """
  The work that an agent is doing now.

  `Wardrik.Agent.read/2` returns it as part of the agent. [Talk to
  agents](https://hexdocs.pm/wardrik/talking.html) introduces runs, and
  [Approvals](https://hexdocs.pm/wardrik/approvals.html) introduces calls that wait.

    * `:doing` - every tool call running, oldest first, or else the one thing it's doing. Each is
      the protocol's `doing` map.
    * `:since` - when it started.
    * `:pending` - how many messages wait behind it.
  """

  use Wardrik.Type,
    schema: ["defs", "$defs", "activity"],
    fields: [doing: "doing", since: {"since", :datetime}, pending: "pending"]
end
