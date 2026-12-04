defmodule Wardrik.Triggers.Runs do
  @moduledoc """
  When one of an agent's triggers runs next, when its last run ended, and how that run went. See
  `Wardrik.Triggers.runs/2`.

    * `next_at` - `nil` for a webhook, or for an `at` that has run.
    * `last_at` and `last_status` - `nil` before the trigger's first run. `last_status` is one of
      `t:Wardrik.Triggers.Trigger.status/0`.
  """

  @enforce_keys [:name, :next_at, :last_at, :last_status]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          name: String.t(),
          next_at: DateTime.t() | nil,
          last_at: DateTime.t() | nil,
          last_status: Wardrik.Triggers.Trigger.status() | nil
        }
end
