defmodule Wardrik.WorkflowRuns do
  @moduledoc """
  Follows the runs of workflows: whether a run succeeded, what each job did, and what it's doing
  now. It also cancels a run, and runs it again.

  A run is one time through a workflow. If a workflow is like a CI pipeline, a run is like one
  build. `Wardrik.Workflows.run/2` starts a run. [Run
  workflows](https://hexdocs.pm/wardrik/workflows.html) starts one and follows it.

      Wardrik.WorkflowRuns.get(scope, owner: "acme", run: "wfr_01JF8X5RQ2")
      #=> {:ok, %Wardrik.WorkflowRun{status: :failure, jobs: [...]}}

      Wardrik.WorkflowRuns.rerun(scope, owner: "acme", run: "wfr_01JF8X5RQ2")
      #=> {:ok, %Wardrik.WorkflowRun{status: :running, ...}}
  """

  use Wardrik.Operations.Functions, prefix: "workflow_runs"
end
