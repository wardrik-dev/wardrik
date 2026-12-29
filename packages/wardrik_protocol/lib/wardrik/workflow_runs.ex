defmodule Wardrik.WorkflowRuns do
  @moduledoc """
  Operations on the runs of the workflows an owner keeps.

  A run is one time through a workflow. [Run workflows](https://hexdocs.pm/wardrik/workflows.html)
  starts one and follows it.

      Wardrik.WorkflowRuns.get(scope, owner: "acme", run: "wfr_01JF8X5RQ2")
      #=> {:ok, %Wardrik.WorkflowRun{status: :failure, jobs: [...]}}

      Wardrik.WorkflowRuns.rerun(scope, owner: "acme", run: "wfr_01JF8X5RQ2")
      #=> {:ok, %Wardrik.WorkflowRun{status: :running, ...}}

  `Wardrik.Workflows.run/2` starts a run.
  """

  use Wardrik.Operations.Functions, prefix: "workflow_runs"
end
