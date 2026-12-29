defmodule Wardrik.Workflow.Concurrency do
  @moduledoc """
  A workflow's `concurrency`: the group whose runs run one at a time.

  Use it when two runs of a `Wardrik.Workflow` must not overlap, such as two deploys to one
  environment. [Run workflows](workflows.md) introduces workflows and runs.

      concurrency: deploy-${{ inputs.environment }}

      concurrency:
        group: deploy-${{ inputs.environment }}
        cancel-in-progress: true

    * `group` names the group. It may read `inputs`, `event` and `run`, so runs with different
      inputs can fall in different groups. A run's group is set as it starts. Groups belong to
      the workflow's owner, so two owners' groups with the same name are apart.
    * A run waits with the status `pending` while another run of its group runs. When that run
      ends, the pending run starts.
    * A group keeps one pending run at most. A run that starts while one is pending cancels the
      pending one, and waits in its place, so the newest run is the one that runs next.
    * With `cancel-in-progress: true`, a run that starts cancels the run in progress, and the
      pending run, and starts at once.
  """

  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Fields

  @enforce_keys [:group, :cancel_in_progress]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{group: Template.t(), cancel_in_progress: boolean()}

  @contexts ["inputs", "event", "run"]
  @where "concurrency"

  @doc "Reads `concurrency` from a workflow's fields. `nil` when the workflow has none."
  @spec decode(term()) :: {:ok, t() | nil} | {:error, String.t()}
  def decode(nil), do: {:ok, nil}

  def decode(group) when is_binary(group), do: decode(%{"group" => group})

  def decode(%{} = fields) do
    with :ok <- Fields.check_keys(fields, ["group", "cancel-in-progress"], @where),
         {:ok, group} <- fetch_group(fields),
         {:ok, cancel} <- Fields.fetch_boolean(fields, "cancel-in-progress", @where),
         do: {:ok, %__MODULE__{group: group, cancel_in_progress: cancel}}
  end

  def decode(_fields),
    do: {:error, "concurrency is a group's name, or a map with group and cancel-in-progress"}

  defp fetch_group(fields) do
    case Fields.fetch_template(fields, "group", @contexts, @where) do
      {:ok, nil} -> {:error, "concurrency needs a group"}
      result -> result
    end
  end

  @doc "Returns the run's group, from the contexts the run starts with."
  @spec name_group(t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def name_group(%__MODULE__{group: group}, contexts) do
    case Template.render(group, contexts) do
      {:ok, ""} -> {:error, "The concurrency group is empty."}
      {:ok, name} -> {:ok, name}
      {:error, why} -> {:error, "The concurrency group couldn't be written: #{why}"}
    end
  end
end
