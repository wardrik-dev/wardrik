defmodule Wardrik.Ceiling.Spent do
  @moduledoc """
  What one model or tool call spent, given to `c:Wardrik.Ceiling.record/2`.

    * `:context` - the call's `Wardrik.Context`, after it ran.
    * `:amounts` - any of `:input_tokens`, `:output_tokens`, `:usd` and `:unpriced_calls`. A key
      is left out when the call spent none of it. `:unpriced_calls` counts model calls with no
      price, whose cost `:usd` doesn't include.
  """

  @enforce_keys [:context, :amounts]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{context: Wardrik.Context.t(), amounts: %{optional(atom()) => number()}}
end
