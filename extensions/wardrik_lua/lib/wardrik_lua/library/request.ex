defmodule WardrikLua.Library.Request do
  @moduledoc "What `run_lua` asks a `WardrikLua.Library` for: a script's path, with the turn's context."

  @enforce_keys [:context, :path]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{context: Wardrik.Context.t(), path: String.t()}
end
