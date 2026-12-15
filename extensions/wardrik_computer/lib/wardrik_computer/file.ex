defmodule WardrikComputer.File do
  @moduledoc "A file to write in a computer: its absolute `path` and its `content`."

  @enforce_keys [:path, :content]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{path: String.t(), content: binary()}
end
