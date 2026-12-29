defmodule Wardrik.Workflows.JobRun do
  @moduledoc """
  The progress of one job in a workflow's run.

  It's part of a `Wardrik.Workflows.Run`. `Wardrik.Workflow.Job` describes the job itself, and
  [Run workflows](workflows.md) introduces jobs and runs.

    * `status` - `:waiting`, `:running`, then `:success`, `:failure`, `:cancelled` or `:skipped`.
    * `attempt` - `1`, and one more each time the job runs again.
    * `steps` - how each of its steps ran, in order, for the current attempt.
    * `outputs` - the job's outputs, once it ends.
    * `error` - why the job failed, when no step says why.
    * `instances` - for a job with a `strategy`, how each combination of its matrix is going, in
      order, each a `JobRun` with its `matrix` values.
  """

  alias Wardrik.Workflows.StepRun

  @enforce_keys [:id]
  defstruct [
    :id,
    :started_at,
    :finished_at,
    :error,
    :matrix,
    instances: [],
    status: :waiting,
    attempt: 1,
    steps: [],
    outputs: %{}
  ]

  @type status() :: :waiting | :running | :success | :failure | :cancelled | :skipped

  @type t() :: %__MODULE__{
          id: String.t(),
          status: status(),
          attempt: pos_integer(),
          steps: [StepRun.t()],
          outputs: %{String.t() => term()},
          error: String.t() | nil,
          matrix: map() | nil,
          instances: [t()],
          started_at: DateTime.t() | nil,
          finished_at: DateTime.t() | nil
        }

  @doc "Returns `true` once the job has ended, however it ended."
  @spec finished?(t()) :: boolean()
  def finished?(%__MODULE__{status: status}),
    do: status in [:success, :failure, :cancelled, :skipped]
end
