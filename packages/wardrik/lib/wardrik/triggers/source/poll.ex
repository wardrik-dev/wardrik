defmodule Wardrik.Triggers.Source.Poll do
  @moduledoc """
  What a trigger passes to `c:Wardrik.Triggers.Source.poll/2` on each run.

    * `settings` - the settings the source read from its key in the trigger.
    * `kept` - what the previous poll returned to keep, or `nil` on the trigger's first poll.
  """

  @enforce_keys [:settings, :kept]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{settings: term(), kept: Wardrik.Triggers.Source.kept() | nil}
end
