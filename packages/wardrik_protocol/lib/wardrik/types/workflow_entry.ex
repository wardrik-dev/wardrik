defmodule Wardrik.WorkflowEntry do
  @moduledoc """
  A workflow an owner keeps.

    * `:owner` - who keeps it, as your app names them, or `"deployment"`.
    * `:name` - the name that `Wardrik.Workflows.run/2` takes.
    * `:source` - `:config` for a workflow in Wardrik's configuration, `:runtime` for a saved one.
    * `:workflow` - the workflow, as a workflow file holds it: `"name"`, `"on"`, `"env"` and
      `"jobs"`.
  """

  use Wardrik.Type,
    schema: ["workflow_entry"],
    fields: [
      owner: "owner",
      name: "name",
      source: {"source", [:config, :runtime]},
      workflow: "workflow"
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
