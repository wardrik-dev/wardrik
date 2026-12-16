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

  @set_home ~S"""
  if [ -z "$HOME" ]; then HOME=$(eval echo "~$(id -un)"); fi
  case "$HOME" in /*) ;; *) HOME=/tmp ;; esac
  export HOME
  """

  @with_shell @set_home <>
                ~S"""
                if command -v bash >/dev/null 2>&1; then exec bash -c "$1"; else exec sh -c "$1"; fi
                """

  @doc "Returns the `argv` that runs `script` with `bash`, or with `sh` where there's no `bash`. `HOME` is set."
  @spec shell(String.t()) :: [String.t(), ...]
  def shell(script), do: ["sh", "-c", @with_shell, "sh", script]

  @doc "Returns `sh` lines that set `HOME` to the user's home directory where it isn't set."
  @spec set_home() :: String.t()
  def set_home, do: @set_home
end
