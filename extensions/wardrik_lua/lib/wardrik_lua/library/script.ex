defmodule WardrikLua.Library.Script do
  @moduledoc "A script that a `WardrikLua.Library` read: its text and its file's labels."

  @enforce_keys [:text]
  defstruct [:text, labels: []]

  @type t() :: %__MODULE__{text: String.t(), labels: [String.t()]}
end
