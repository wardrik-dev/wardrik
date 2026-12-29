defmodule Wardrik.Workflows do
  @moduledoc """
  Saves workflows while your app runs, and starts runs of them. A workflow is a list of jobs that
  always run in the same order, such as "find the problem, fix it, review the fix". An agent does
  the work of a step, but never decides which step comes next.

  A workflow looks like a CI pipeline: it's a file with jobs and steps, and each step runs a
  command (`run:`) or asks an agent (`agent:`). [Run
  workflows](https://hexdocs.pm/wardrik/workflows.html) writes a first one, and
  `Wardrik.WorkflowRuns` follows its runs. The owner in each call is a user, a team or anything
  else that your app names. [Who may do what](https://hexdocs.pm/wardrik/access.html) introduces
  owners.

      Wardrik.Workflows.put(scope, owner: "acme", name: "fix-issue", workflow: workflow)
      #=> {:ok, %Wardrik.WorkflowEntry{owner: "acme", name: "fix-issue", source: :runtime, ...}}

      Wardrik.Workflows.run(scope, owner: "acme", name: "fix-issue", inputs: %{"issue" => "42"})
      #=> {:ok, %Wardrik.WorkflowRun{status: :running, ...}}

  `Wardrik.Workflow`, in the `wardrik` package, lists every key of a workflow. No owner can save a
  workflow with the same name as a workflow in Wardrik's `:workflows` option.

  A workflow whose `on` has `webhook` starts a run for each request that `deliver/2` passes it and
  its webhook verifies. Over HTTP, a service sends its requests to
  `/v1/owners/OWNER/workflows/NAME/hook`. Runs that a schedule or a webhook starts act for whoever
  saved the workflow last, or for the deployment when the workflow is in Wardrik's `:workflows`
  option.

  A run acts for whoever starts it, so its steps ask agents as that person. When a job runs on a
  runner, your authorizer also decides `runner.use` on `{:runner, name}`.
  """

  use Wardrik.Operations.Functions, prefix: "workflows"
end
