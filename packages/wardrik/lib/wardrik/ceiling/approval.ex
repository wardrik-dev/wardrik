defmodule Wardrik.Ceiling.Approval do
  @moduledoc """
  A person's approval of a model call a `Wardrik.Ceiling` asked about, given to
  `c:Wardrik.Ceiling.approve/2`.

  [Approvals](approvals.md) shows how people decide calls.

    * `:context` - the waiting call's `Wardrik.Context`.
    * `:note` - what the person said with it, or `nil`.
    * `:by` - who approved, from the metadata given to `WardrikCore.resume/3`, or `nil`.
  """

  @enforce_keys [:context]
  defstruct [:context, :note, :by]

  @type t() :: %__MODULE__{
          context: Wardrik.Context.t(),
          note: String.t() | nil,
          by: String.t() | nil
        }
end
