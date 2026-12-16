defmodule WardrikComputer.Command do
  @moduledoc """
  A program for a `WardrikComputer.Adapter` to run: its `argv`, its extra environment variables in
  `env`, and the most milliseconds it may take.
  """

  alias WardrikComputer.Script

  @enforce_keys [:argv, :timeout]
  defstruct [:argv, :timeout, env: %{}]

  @type t() :: %__MODULE__{
          argv: [String.t(), ...],
          timeout: pos_integer(),
          env: %{String.t() => String.t()}
        }

  @doc "Returns the `argv` that runs `script` with `bash`, or with `sh` where there's no `bash`. `HOME` is set."
  @spec shell(String.t()) :: [String.t(), ...]
  def shell(script), do: Script.build_argv("shell-run", [script])
end
