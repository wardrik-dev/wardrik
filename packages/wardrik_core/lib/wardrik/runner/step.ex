defmodule Wardrik.Runner.Step do
  @moduledoc """
  A shell step for a `Wardrik.Runner` to run.

  `c:Wardrik.Runner.run/2` gets it. [Run workflows](https://hexdocs.pm/wardrik/workflows.html)
  introduces workflows and their steps.

    * `key` - unique to one attempt at the step. Running a key twice runs the command once.
    * `machine` - where the step runs. Steps with the same `machine` share their files.
    * `script` - the shell script.
    * `env` - environment variables for the script, besides those the runner sets.
    * `directory` - where the script starts, absolute or relative to the runner's own directory.
      The runner's own directory if `nil`.
    * `timeout` - the most milliseconds the step may take.
  """

  @enforce_keys [:key, :machine, :script, :timeout]
  defstruct [:key, :machine, :script, :timeout, :directory, env: %{}]

  @type t() :: %__MODULE__{
          key: String.t(),
          machine: String.t(),
          script: String.t(),
          timeout: pos_integer(),
          directory: String.t() | nil,
          env: %{String.t() => String.t()}
        }
end
