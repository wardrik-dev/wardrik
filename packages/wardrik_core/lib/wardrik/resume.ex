defmodule Wardrik.Resume do
  @moduledoc """
  The answer that a parked step runs again with. It holds the reason that the step parked, and the
  `input` and `metadata` given to `WardrikCore.resume/3`.
  """

  @enforce_keys [:reason, :input]
  defstruct [:reason, :input, metadata: %{}]

  @type t() :: %__MODULE__{reason: term(), input: term(), metadata: map()}
end
