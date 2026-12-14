defmodule Wardrik.Policy.Replay.Change do
  @moduledoc """
  A recorded call that a policy would decide differently.

    * `:recorded` - the `Wardrik.Policy.Recorded` call, with the decision it had.
    * `:decision` - the `Wardrik.Policy.Decision` the policy would make now.
  """

  @enforce_keys [:recorded, :decision]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          recorded: Wardrik.Policy.Recorded.t(),
          decision: Wardrik.Policy.Decision.t()
        }
end
