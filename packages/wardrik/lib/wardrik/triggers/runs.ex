defmodule Wardrik.Triggers.Runs do
  @moduledoc """
  The state of one trigger: when it runs next, when its last run ended, how that run went, and
  whether the trigger is paused. `Wardrik.Triggers.runs/2` returns it.

  [Triggers](triggers.md) introduces triggers.

    * `next_at` - `nil` for a webhook, for an `at` that has run, or while it's paused.
    * `last_at` and `last_status` - `nil` before the trigger's first run. `last_status` is one of
      `t:Wardrik.Triggers.Trigger.status/0`.
    * `paused_at` and `paused_reason` - `nil` while it isn't paused. `paused_reason` is
      `:requested` when `Wardrik.Triggers.pause/2` paused it, or `:failures` when it reached its
      `max_failures`. A paused trigger's `next_at` is `nil`.
  """

  @enforce_keys [:name, :next_at, :last_at, :last_status]
  defstruct @enforce_keys ++ [:paused_at, :paused_reason]

  @type t() :: %__MODULE__{
          name: String.t(),
          next_at: DateTime.t() | nil,
          last_at: DateTime.t() | nil,
          last_status: Wardrik.Triggers.Trigger.status() | nil,
          paused_at: DateTime.t() | nil,
          paused_reason: :requested | :failures | nil
        }
end
