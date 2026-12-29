defmodule Wardrik.Workflow.Step do
  @moduledoc """
  One step of a job. Its `action` says what it does: `Wardrik.Workflow.Shell` for `run:`,
  `Wardrik.Workflow.Ask` for `agent:` with a `prompt:`, or `Wardrik.Workflow.Call` for
  `uses: tool/NAME`.

  Steps belong to a `Wardrik.Workflow.Job` and run in order. [Run workflows](workflows.md)
  introduces them.

    * `id` - how later steps and the job's `outputs` name it, in `steps.ID.outputs.NAME`.
      Defaults to `step-1`, `step-2`, ... by position.
    * `name` - what people see. Defaults to the `id`.
    * `if` - the step runs only when this is true. See `Wardrik.Workflow` for when it's read.
    * `env` - environment variables for a `run:` step, besides the job's and the workflow's.
    * `timeout-minutes` - the most minutes the step may take. Defaults to the job's.
    * `continue-on-error` - the job goes on, and counts as succeeding, when the step fails.
  """

  alias Wardrik.Expression
  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Ask
  alias Wardrik.Workflow.Call
  alias Wardrik.Workflow.Fields
  alias Wardrik.Workflow.Shell

  @enforce_keys [:id, :name, :if, :action]
  defstruct [:id, :name, :if, :action, :timeout, env: %{}, continue_on_error: false]

  @type t() :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          if: Expression.t(),
          action: Shell.t() | Ask.t() | Call.t(),
          env: %{String.t() => Template.t()},
          timeout: pos_integer() | nil,
          continue_on_error: boolean()
        }

  @actions [Shell, Call, Ask]
  @keys ["id", "name", "if", "env", "timeout-minutes", "continue-on-error"]

  @doc """
  Reads a step from its fields.

  ## Options

    * `:position` - its place in the job, from `0`. It makes the default `id`.
    * `:contexts` - the contexts its expressions may name.
    * `:at` - where the step is, for messages, such as `jobs.test.steps[0]`.
  """
  @spec decode(term(), position: non_neg_integer(), contexts: [String.t()], at: String.t()) ::
          {:ok, t()} | {:error, String.t()}
  def decode(fields, opts) when is_map(fields) do
    position = Keyword.fetch!(opts, :position)
    contexts = Keyword.fetch!(opts, :contexts)
    where = Keyword.fetch!(opts, :at)

    with {:ok, action} <- find_action(fields, where),
         :ok <- Fields.check_keys(fields, @keys ++ action.keys(), where),
         {:ok, id} <- fetch_id(fields, position, where),
         {:ok, name} <- Fields.fetch_text(fields, "name", where, id),
         {:ok, condition} <- Fields.fetch_expression(fields, "if", contexts, where, "success()"),
         {:ok, env} <- Fields.fetch_templates(fields, "env", contexts, where),
         {:ok, timeout} <- Fields.fetch_minutes(fields, "timeout-minutes", nil, where),
         {:ok, continue} <- Fields.fetch_boolean(fields, "continue-on-error", where),
         {:ok, decoded} <- action.decode(fields, contexts: contexts, at: where) do
      step = %__MODULE__{
        id: id,
        name: name,
        if: condition,
        action: decoded,
        env: env,
        timeout: timeout,
        continue_on_error: continue
      }

      {:ok, step}
    end
  end

  def decode(_fields, opts), do: {:error, "#{opts[:at]} is a map"}

  defp find_action(fields, where) do
    case find_marks(fields) do
      [action] -> {:ok, action}
      [] -> {:error, "#{where} needs one of #{describe_marks()}"}
      _several -> {:error, "#{where} has only one of #{describe_marks()}"}
    end
  end

  defp find_marks(fields) do
    found = Enum.filter(@actions, &Map.has_key?(fields, mark(&1)))
    Enum.reject(found, &owned_by_another?(&1, found))
  end

  defp owned_by_another?(action, found),
    do: Enum.any?(found, &(&1 != action and mark(action) in &1.keys()))

  defp describe_marks do
    Enum.map_join(@actions, " or ", &mark/1)
  end

  defp mark(action) do
    [mark | _rest] = action.keys()
    mark
  end

  defp fetch_id(fields, position, where) do
    case Map.fetch(fields, "id") do
      {:ok, id} -> Fields.check_name(id, "#{where}.id")
      :error -> {:ok, "step-#{position + 1}"}
    end
  end
end
