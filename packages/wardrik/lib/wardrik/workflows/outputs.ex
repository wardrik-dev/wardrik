defmodule Wardrik.Workflows.Outputs do
  @moduledoc """
  Gives an agent the tool `workflow_result` while it answers a workflow step that names
  `outputs`. See `Wardrik.Workflow.Ask`.

  `Wardrik.Workflow` describes steps, and [Run workflows](workflows.md) introduces them.

    * The tool's arguments are the step's outputs, checked against their JSON Schemas. A call that
      doesn't match is refused with the reason, so the model can fix it.
    * The last call that matches gives the step its outputs.
    * The tool is offered only in the conversation that the step asks in.

  Every agent gets this capability.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Tool
  alias Wardrik.Workflow
  alias Wardrik.Workflow.Ask
  alias Wardrik.Workflow.Step
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run

  @name "workflow_result"

  @doc "Returns the name of the tool that gives a step its outputs."
  @spec tool_name() :: String.t()
  def tool_name, do: @name

  @impl Wardrik.Capability
  def tools(%Wardrik.Context{conversation: "workflow." <> key}, instance) do
    wardrik = Wardrik.Instance.fetch!(instance)

    case find_ask(wardrik, String.split(key, ".")) do
      %Ask{outputs: outputs} = ask when map_size(outputs) > 0 ->
        [result(wardrik, String.replace(key, ".", "/"), ask)]

      _other ->
        []
    end
  end

  def tools(_context, _instance), do: []

  defp find_ask(wardrik, [run_id, job_id, attempt, _instance, index]),
    do: find_ask(wardrik, [run_id, job_id, attempt, index])

  defp find_ask(wardrik, [run_id, job_id, _attempt, index]) do
    with %Run{workflow: workflow} <- Records.get(wardrik, run_id),
         {:ok, job} <- Workflow.fetch_job(workflow, job_id),
         [%Step{action: action} | _rest] <- Enum.drop(job.steps, String.to_integer(index)),
         do: action
  end

  defp find_ask(_wardrik, _parts), do: nil

  defp result(wardrik, key, ask) do
    Tool.new!(
      name: @name,
      description: """
      Gives the workflow step its outputs. Call it once you're done, with every output. The \
      workflow reads only what this tool gets, not your reply.
      """,
      schema: Ask.schema(ask),
      run: fn outputs, _context -> keep(wardrik, key, outputs) end
    )
  end

  defp keep(wardrik, key, outputs) do
    :ok = Records.put_result(wardrik, key, outputs)
    {:ok, "The step has its outputs."}
  end
end
