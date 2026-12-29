defmodule Wardrik.Policy.Replay.Change do
  @moduledoc """
  A recorded call that a policy would decide differently.

  It's part of a `Wardrik.Policy.Replay`. [Policies](policies.md) introduces policies.

    * `:record` - the `Wardrik.Policy.Record` of the call, with the decision it had.
    * `:decision` - the `Wardrik.Policy.Decision` the policy would make now.
  """

  @enforce_keys [:record, :decision]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          record: Wardrik.Policy.Record.t(),
          decision: Wardrik.Policy.Decision.t()
        }
end
