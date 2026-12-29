defmodule Wardrik.Workflow.Attempt do
  @moduledoc """
  One attempt at a step, which `c:Wardrik.Workflow.Action.run/2` gets.

  `Wardrik.Workflow.Step` describes a step, and [Run workflows](workflows.md) introduces
  workflows.

    * `key` - unique to the attempt. Running the same key again must not do the work twice.
    * `scope` - whom the run acts for, with actor `{:workflow, run_id}`.
    * `owner` - the run's owner, whose agents the steps name.
    * `runner` - the runner that the job's `runs-on` names, or `nil` without one.
    * `machine` - the machine of the job's runner in this run.
    * `env` - the environment variables for the step, each value rendered.
    * `timeout` - the most milliseconds the step may take.
    * `contexts` - what the step's expressions read, in the shape that
      `Wardrik.Expression.evaluate/2` takes.
  """

  @enforce_keys [:key, :scope, :owner, :env, :timeout, :contexts]
  defstruct [:key, :scope, :owner, :runner, :machine, :env, :timeout, :contexts]

  @type t() :: %__MODULE__{
          key: String.t(),
          scope: Wardrik.Scope.t(),
          owner: String.t(),
          runner: Wardrik.Runner.entry() | nil,
          machine: String.t() | nil,
          env: %{String.t() => String.t()},
          timeout: pos_integer(),
          contexts: Wardrik.Expression.contexts()
        }
end
