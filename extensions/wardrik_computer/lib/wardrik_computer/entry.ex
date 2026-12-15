defmodule WardrikComputer.Entry do
  @moduledoc "A computer that exists: its `id`, and when it was last used."

  @enforce_keys [:id, :used_at]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{id: String.t(), used_at: DateTime.t()}
end
