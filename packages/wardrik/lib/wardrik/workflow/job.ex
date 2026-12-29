defmodule Wardrik.Workflow.Job do
  @moduledoc """
  A job of a workflow: steps that run in order, after the jobs it `needs`.

  A `Wardrik.Workflow` has one or more jobs, and each item of a job's `steps` is a
  `Wardrik.Workflow.Step`. [Run workflows](workflows.md) introduces them.

    * `name` - what people see. Defaults to the job's ID, its key under `jobs`.
    * `needs` - a job, or a list of jobs, that must finish first. Their outputs are in
      `needs.JOB.outputs`, and their results in `needs.JOB.result`.
    * `if` - the job runs only when this is true. It's skipped otherwise.
    * `runs-on` - the host's name for the runner that its `run:` steps run on. Required when the
      job has a `run:` step. Jobs of one run with the same `runs-on` run on the same machine, so
      they share its files.
    * `env` - environment variables for its `run:` steps, besides the workflow's.
    * `outputs` - values that jobs which need this one read, usually from its steps:
      `branch: ${{ steps.push.outputs.branch }}`.
    * `steps` - a list of `Wardrik.Workflow.Step`.
    * `timeout-minutes` - the most minutes each step may take, unless it sets its own. Defaults
      to `360`.
    * `continue-on-error` - the run goes on, and counts as succeeding, when the job fails.
    * `send-back` - see `Wardrik.Workflow.SendBack`.
    * `strategy` - runs the job once for each combination of a matrix. See
      `Wardrik.Workflow.Strategy`.
  """

  alias Wardrik.Expression
  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Fields
  alias Wardrik.Workflow.SendBack
  alias Wardrik.Workflow.Shell
  alias Wardrik.Workflow.Step
  alias Wardrik.Workflow.Strategy

  @enforce_keys [:id, :name, :needs, :if, :steps, :timeout]
  defstruct [
    :id,
    :name,
    :if,
    :runs_on,
    :send_back,
    :strategy,
    :timeout,
    needs: [],
    steps: [],
    env: %{},
    outputs: %{},
    continue_on_error: false
  ]

  @type t() :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          needs: [String.t()],
          if: Expression.t(),
          runs_on: String.t() | nil,
          env: %{String.t() => Template.t()},
          outputs: %{String.t() => Template.t()},
          steps: [Step.t(), ...],
          timeout: pos_integer(),
          continue_on_error: boolean(),
          send_back: SendBack.t() | nil,
          strategy: Strategy.t() | nil
        }

  @keys [
    "name",
    "needs",
    "if",
    "runs-on",
    "env",
    "outputs",
    "steps",
    "timeout-minutes",
    "continue-on-error",
    "send-back",
    "strategy"
  ]

  @job_contexts ["inputs", "event", "needs", "env", "run", "job", "sent_back"]
  @step_contexts @job_contexts ++ ["steps", "secrets", "matrix"]
  @default_minutes 360

  @doc "The contexts that a job's `if` may name."
  @spec job_contexts() :: [String.t()]
  def job_contexts, do: @job_contexts

  @doc "The contexts that a job's steps, `env`, `outputs` and `send-back` may name."
  @spec step_contexts() :: [String.t()]
  def step_contexts, do: @step_contexts

  @doc "Reads the job `id` from its fields."
  @spec decode(String.t(), term()) :: {:ok, t()} | {:error, String.t()}
  def decode(id, fields) when is_map(fields) do
    where = "jobs.#{id}"

    with {:ok, id} <- Fields.check_name(id, where),
         :ok <- Fields.check_keys(fields, @keys, where),
         {:ok, name} <- Fields.fetch_text(fields, "name", where, id),
         {:ok, needs} <- Fields.fetch_names(fields, "needs", where),
         {:ok, condition} <-
           Fields.fetch_expression(fields, "if", @job_contexts, where, "success()"),
         {:ok, runs_on} <- Fields.fetch_text(fields, "runs-on", where),
         {:ok, env} <- Fields.fetch_templates(fields, "env", @step_contexts, where),
         {:ok, outputs} <- Fields.fetch_templates(fields, "outputs", @step_contexts, where),
         {:ok, timeout} <-
           Fields.fetch_minutes(fields, "timeout-minutes", @default_minutes, where),
         {:ok, continue} <- Fields.fetch_boolean(fields, "continue-on-error", where),
         {:ok, send_back} <- decode_send_back(fields, where),
         {:ok, strategy} <- decode_strategy(fields, where),
         {:ok, steps} <- decode_steps(fields, where) do
      job = %__MODULE__{
        id: id,
        name: name,
        needs: needs,
        if: condition,
        runs_on: runs_on,
        env: env,
        outputs: outputs,
        steps: steps,
        timeout: timeout,
        continue_on_error: continue,
        send_back: send_back,
        strategy: strategy
      }

      check_runs_on(job, where)
    end
  end

  def decode(id, _fields), do: {:error, "jobs.#{id} is a map with steps"}

  defp decode_send_back(%{"send-back" => fields}, where),
    do: SendBack.decode(fields, contexts: @step_contexts, at: "#{where}.send-back")

  defp decode_send_back(_fields, _where), do: {:ok, nil}

  defp decode_strategy(%{"strategy" => fields}, where),
    do: Strategy.decode(fields, contexts: @job_contexts, at: "#{where}.strategy")

  defp decode_strategy(_fields, _where), do: {:ok, nil}

  defp decode_steps(%{"steps" => [_first | _rest] = steps}, where) do
    steps
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {fields, position}, {:ok, decoded} ->
      opts = [position: position, contexts: @step_contexts, at: "#{where}.steps[#{position}]"]

      case Step.decode(fields, opts) do
        {:ok, step} -> {:cont, {:ok, [step | decoded]}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
    |> check_step_ids(where)
  end

  defp decode_steps(_fields, where), do: {:error, "#{where} needs steps, a list of at least one"}

  defp check_step_ids({:ok, reversed}, where) do
    steps = Enum.reverse(reversed)
    ids = Enum.map(steps, & &1.id)

    case ids -- Enum.uniq(ids) do
      [] -> {:ok, steps}
      [id | _rest] -> {:error, "#{where} has two steps with the id #{id}"}
    end
  end

  defp check_step_ids(error, _where), do: error

  defp check_runs_on(%__MODULE__{runs_on: nil} = job, where) do
    if Enum.any?(job.steps, &match?(%Step{action: %Shell{}}, &1)),
      do: {:error, "#{where} has a run step, so it needs runs-on"},
      else: {:ok, job}
  end

  defp check_runs_on(job, _where), do: {:ok, job}
end
