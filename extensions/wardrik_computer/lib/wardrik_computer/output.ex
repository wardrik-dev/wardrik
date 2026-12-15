defmodule WardrikComputer.Output do
  @moduledoc "What a command answered: its exit `status`, and the `text` it wrote to stdout and stderr."

  @enforce_keys [:status, :text]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{status: non_neg_integer(), text: String.t()}
end
