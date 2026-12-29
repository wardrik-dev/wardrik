defmodule Wardrik.Triggers.Source.Poll do
  @moduledoc """
  One check of a trigger's source. `c:Wardrik.Triggers.Source.poll/2` gets it on each run of the
  trigger.

  [Triggers](triggers.md) introduces triggers and sources.

    * `agent` - the ID of the agent whose trigger polls. Use it to find whose account to read,
      such as the agent's owner's. Don't take that from `settings`, since an agent can write any
      settings, including another owner's name.
    * `settings` - the settings the source read from its key in the trigger.
    * `kept` - what the previous poll returned to keep, or `nil` on the trigger's first poll.
  """

  @enforce_keys [:settings, :kept]
  defstruct [:agent | @enforce_keys]

  @type t() :: %__MODULE__{
          agent: String.t() | nil,
          settings: term(),
          kept: Wardrik.Triggers.Source.kept() | nil
        }
end
