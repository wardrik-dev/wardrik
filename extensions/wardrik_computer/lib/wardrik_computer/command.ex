defmodule WardrikComputer.Command do
  @moduledoc """
  A program for a `WardrikComputer.Adapter` to run: its `argv`, its extra environment variables in
  `env`, and the most milliseconds it may take.
  """

  @enforce_keys [:argv, :timeout]
  defstruct [:argv, :timeout, env: %{}]

  @type t() :: %__MODULE__{
          argv: [String.t(), ...],
          timeout: pos_integer(),
          env: %{String.t() => String.t()}
        }

  @with_shell ~S"""
  if command -v bash >/dev/null 2>&1; then exec bash -c "$1"; else exec sh -c "$1"; fi
  """

  @doc "Returns the `argv` that runs `script` with `bash`, or with `sh` where there's no `bash`."
  @spec shell(String.t()) :: [String.t(), ...]
  def shell(script), do: ["sh", "-c", @with_shell, "sh", script]
end
