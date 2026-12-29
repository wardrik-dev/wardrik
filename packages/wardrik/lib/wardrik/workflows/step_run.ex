defmodule Wardrik.Workflows.StepRun do
  @moduledoc """
  The result of one step in a workflow's run.

  It's part of a `Wardrik.Workflows.JobRun`. `Wardrik.Workflow.Step` describes the step itself,
  and [Run workflows](workflows.md) introduces steps and runs.

    * `outcome` - how it ended: `:success`, `:failure` or `:skipped`.
    * `conclusion` - the same, except `:success` for a failure that `continue-on-error` let pass.
    * `outputs`, `summary`, `log` and `usage` - as in `Wardrik.Workflow.Result`.
    * `started_at` and `finished_at` - when the step started and ended. `nil` for a skipped step.
  """

  @enforce_keys [:id, :name, :outcome, :conclusion]
  defstruct [
    :id,
    :name,
    :outcome,
    :conclusion,
    :usage,
    :started_at,
    :finished_at,
    outputs: %{},
    summary: "",
    log: ""
  ]

  @type status() :: :success | :failure | :skipped

  @type t() :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          outcome: status(),
          conclusion: status(),
          outputs: %{String.t() => term()},
          summary: String.t(),
          log: String.t(),
          usage: %{String.t() => non_neg_integer()} | nil,
          started_at: DateTime.t() | nil,
          finished_at: DateTime.t() | nil
        }
end
