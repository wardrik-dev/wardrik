defmodule Wardrik.Workflows do
  @moduledoc """
  Operations on the workflows an owner keeps, and on starting runs of them.

      Wardrik.Workflows.put(scope, owner: "acme", name: "fix-issue", workflow: workflow)
      #=> {:ok, %Wardrik.WorkflowEntry{owner: "acme", name: "fix-issue", source: :runtime, ...}}

      Wardrik.Workflows.run(scope, owner: "acme", name: "fix-issue", inputs: %{"issue" => "42"})
      #=> {:ok, %Wardrik.WorkflowRun{status: :running, ...}}

  A workflow has jobs, and each job has steps that run commands (`run:`) or ask agents (`agent:`).
  See `Wardrik.Workflow` in the `wardrik` package. No owner can save a workflow with the same
  name as a workflow in Wardrik's `:workflows` option.

  A run acts for whoever starts it: its agent steps ask agents as them. Running a job on a runner
  is `runner.use` on `{:runner, name}` too, which your authorizer decides. See
  `Wardrik.WorkflowRuns` to follow, cancel and rerun runs.
  """

  use Wardrik.Operations.Functions, prefix: "workflows"
end
