defmodule Wardrik.WorkflowEntry do
  @moduledoc """
  A workflow an owner keeps.

    * `:owner` - your app's name for who keeps it, or `"deployment"`.
    * `:name` - the name that `Wardrik.Workflows.run/2` takes.
    * `:source` - `:config` for a workflow in Wardrik's configuration, `:runtime` for a saved one.
    * `:saved_by` - who saved it last. Runs that its schedule or webhook starts act for them. `nil`
      for a workflow in Wardrik's configuration, whose runs act for the deployment.
    * `:workflow` - the workflow in the shape of a workflow file: `"name"`, `"on"`, `"env"` and
      `"jobs"`.
    * `:jobs` - the workflow's jobs, each after the jobs that it needs. Each job is a map with
      `"id"`, `"name"`, `"needs"`, `"if"`, `"send_back"` and `"steps"`, the shape that a run's
      jobs have before the run adds its state.
  """

  use Wardrik.Type,
    schema: ["workflow_entry"],
    fields: [
      owner: "owner",
      name: "name",
      source: {"source", [:config, :runtime]},
      saved_by: "saved_by",
      workflow: "workflow",
      jobs: "jobs"
    ]
end

defmodule Wardrik.WorkflowCheck do
  @moduledoc """
  Whether an owner may save a workflow under its name.

    * `:valid` - `true` when saving the workflow would succeed.
    * `:problem` - when `:valid` is `false`, why saving would fail and how to fix it.
  """

  use Wardrik.Type,
    schema: ["workflow_check"],
    fields: [valid: "valid", problem: "problem"]
end

defmodule Wardrik.WorkflowStats do
  @moduledoc """
  How the newest 50 runs of a workflow that have ended went.

    * `:workflow` - the workflow's name.
    * `:runs` - how many runs the stats count, and `:success`, how many of them succeeded.
    * `:duration_ms` - how long the runs took in milliseconds: a map with `"p50"`, the median,
      and `"p95"`. `nil` when no run has ended.
    * `:jobs` - each job: a map with `"id"`, `"name"`, `"runs"`, `"success"`, `"duration_ms"`,
      `"sent_back"`, how many runs sent its work back, `"iterations"`, how many times it ran in a
      run, and `"steps"`. Each step is a map with `"id"`, `"name"`, `"runs"`, `"success"`,
      `"duration_ms"` and `"usage"`, the tokens and cost that an agent step used, added up.
  """

  use Wardrik.Type,
    schema: ["workflow_stats"],
    fields: [
      workflow: "workflow",
      runs: "runs",
      success: "success",
      duration_ms: "duration_ms",
      jobs: "jobs"
    ]
end

defmodule Wardrik.WorkflowSecrets do
  @moduledoc """
  Each secret that a workflow reads, and whether it's found for the principal that needs it.

    * `:secrets` - a map for each secret, with `"name"`, `"use"` (`"webhook"` for the signing
      secret that the workflow's webhook names, `"steps"` for a secret that a job reads as
      `secrets.NAME`), `"principal"`, whom it was looked for, and `"found"`.
  """

  use Wardrik.Type,
    schema: ["workflow_secrets"],
    fields: [secrets: "secrets"]
end
