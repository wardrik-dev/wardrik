defmodule Wardrik.WorkflowRun do
  @moduledoc """
  One time through a workflow: its status, who started it, and what each job did.

  `Wardrik.Workflows.run/2` starts one, and `Wardrik.WorkflowRuns` follows, cancels and reruns
  them. [Run workflows](https://hexdocs.pm/wardrik/workflows.html) introduces workflows, jobs and
  runs.

    * `:id` - the run's ID.
    * `:title` - the run's title, for people: what the workflow's `run-name` wrote as the run
      started, or the workflow's name.
    * `:owner` - who keeps the workflow, and so the run.
    * `:workflow` - the workflow's name.
    * `:status` - `:pending`, `:running`, `:success`, `:failure` or `:cancelled`. A run is
      `:pending` while another run of its concurrency group runs.
    * `:principal` - whom the run acts for: who started it.
    * `:inputs` - the run's inputs, by name.
    * `:event` - what started the run. The run's workflow reads it as `event`.
    * `:trigger` - the trigger of the workflow's `on` that started the run, such as `"schedule-1"`
      or `"webhook"`. `nil` for a run that someone started.
    * `:group` - the run's concurrency group, or `nil` for a workflow without `concurrency`.
    * `:jobs` - each job, after the jobs that it needs: a map with `"id"`, `"status"`, `"attempt"`,
      `"steps"`, `"outputs"`, and `"error"` when it failed without a step saying why. A job with a
      matrix has `"instances"`, one for each combination, each with its `"matrix"`. `nil` from
      `Wardrik.WorkflowRuns.list/2`.
    * `:started_at` and `:finished_at` - when the run started and ended.
  """

  use Wardrik.Type,
    schema: ["workflow_run"],
    fields: [
      id: "id",
      title: "title",
      owner: "owner",
      workflow: "workflow",
      status: {"status", [:pending, :running, :success, :failure, :cancelled]},
      principal: "principal",
      inputs: "inputs",
      event: "event",
      trigger: "trigger",
      group: "group",
      jobs: "jobs",
      started_at: {"started_at", :datetime},
      finished_at: {"finished_at", :datetime}
    ]
end
