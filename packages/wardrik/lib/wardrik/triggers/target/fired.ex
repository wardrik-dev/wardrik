defmodule Wardrik.Triggers.Target.Fired do
  @moduledoc """
  What `c:Wardrik.Triggers.Target.handle_fired/2` is told: how a run of `agent`'s `trigger` went.
  `last` is `true` when the trigger won't run again, such as an `at` trigger after its one run.
  `paused` is `true` when the run paused the trigger because its failures in a row reached its
  `max_failures`.

  [Triggers](triggers.md) introduces triggers.

      %Wardrik.Triggers.Target.Fired{agent: "agt_triage", trigger: "daily", status: :asked}
  """

  @enforce_keys [:agent, :trigger, :status]
  defstruct [:agent, :trigger, :status, last: false, paused: false]

  @type t() :: %__MODULE__{
          agent: String.t(),
          trigger: String.t(),
          status: Wardrik.Triggers.Trigger.status(),
          last: boolean(),
          paused: boolean()
        }
end
