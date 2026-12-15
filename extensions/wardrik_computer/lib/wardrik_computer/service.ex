defmodule WardrikComputer.Service do
  @moduledoc """
  A program a computer keeps running, such as a web app. It starts again when the computer does,
  and it answers HTTP on `port`.

  `name` has lowercase letters, digits and single hyphens.
  """

  @enforce_keys [:name, :argv, :directory, :port]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          name: String.t(),
          argv: [String.t(), ...],
          directory: String.t(),
          port: :inet.port_number()
        }
end
