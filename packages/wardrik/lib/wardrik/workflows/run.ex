defmodule Wardrik.Workflows.Run do
  @moduledoc """
  A run of a workflow: what it was started with, and how each of its jobs is going.

  `Wardrik.Workflows.Engine` returns it. The operations in `Wardrik.WorkflowRuns` return a
  `Wardrik.WorkflowRun` instead, which is what to use in your app. See [Run
  workflows](workflows.md).

    * `status` - `:running`, then `:success`, `:failure` or `:cancelled`. A run of a workflow with
      `concurrency` is `:pending` while it waits for another run of its group to end.
    * `group` - the name of its concurrency group, or `nil`. See `Wardrik.Workflow.Concurrency`.
    * `workflow` - the workflow as it was when the run started, and `source`, the fields it was
      read from. A run keeps both, so changing the workflow changes only later runs.
    * `principal` - whom the run acts for: whoever started it. A run keeps only the principal's
      `id`, so after a restart it acts for a principal with no attributes.
    * `inputs` and `event` - what `inputs` and `event` read in its expressions.
    * `trigger` - the trigger of the workflow's `on` that started it, such as `schedule-1` or
      `webhook`, or `nil` for a run that someone started.
    * `jobs` - a `Wardrik.Workflows.JobRun` for each job, by ID.
    * `sent_back` - for each job that a send-back runs again, what its `sent_back` context reads:
      `from`, `feedback` and `iteration`.
  """

  alias Wardrik.Workflow
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflow.SendBack
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.StepRun

  @enforce_keys [
    :id,
    :title,
    :workflow,
    :source,
    :owner,
    :principal,
    :inputs,
    :event,
    :jobs,
    :started_at
  ]
  defstruct [
    :id,
    :title,
    :workflow,
    :source,
    :owner,
    :principal,
    :inputs,
    :event,
    :trigger,
    :group,
    :jobs,
    :started_at,
    :finished_at,
    sent_back: %{},
    status: :running
  ]

  @type status() :: :pending | :running | :success | :failure | :cancelled

  @type t() :: %__MODULE__{
          id: String.t(),
          title: String.t(),
          status: status(),
          workflow: Workflow.t(),
          source: map(),
          owner: String.t(),
          principal: Wardrik.Principal.t(),
          inputs: map(),
          event: term(),
          trigger: String.t() | nil,
          group: String.t() | nil,
          jobs: %{String.t() => JobRun.t()},
          sent_back: %{String.t() => map()},
          started_at: DateTime.t(),
          finished_at: DateTime.t() | nil
        }

  @doc """
  Returns a new run with every job waiting.

  ## Options

    * `:workflow` - required. The workflow, and `:source`, the fields it was read from.
    * `:title` - required. The run's title, which `Wardrik.Workflow.write_title/2` writes.
    * `:owner` - required. Who keeps the workflow, and so the run.
    * `:principal` - required. Whom the run acts for.
    * `:inputs` - required. The run's inputs, which `Wardrik.Workflow.read_inputs/2` returns.
    * `:event` - what started the run. `nil` unless set.
    * `:trigger` - the trigger that started the run. `nil` unless set.
    * `:group` - the run's concurrency group. A run with a group starts `:pending`.
    * `:at` - required. When the run starts.
  """
  @spec new(String.t(), keyword()) :: t()
  def new(id, opts) do
    %Workflow{} = workflow = Keyword.fetch!(opts, :workflow)
    jobs = Map.new(workflow.jobs, &{&1.id, %JobRun{id: &1.id}})

    %__MODULE__{
      id: id,
      title: Keyword.fetch!(opts, :title),
      workflow: workflow,
      source: Keyword.fetch!(opts, :source),
      owner: Keyword.fetch!(opts, :owner),
      principal: Keyword.fetch!(opts, :principal),
      inputs: Keyword.fetch!(opts, :inputs),
      event: Keyword.get(opts, :event),
      trigger: Keyword.get(opts, :trigger),
      group: Keyword.get(opts, :group),
      status: if(Keyword.get(opts, :group), do: :pending, else: :running),
      jobs: jobs,
      started_at: Keyword.fetch!(opts, :at)
    }
  end

  @doc "Returns the waiting jobs whose needs have all ended, in the workflow's order."
  @spec ready(t()) :: [Job.t()]
  def ready(%__MODULE__{status: :running} = run) do
    for %Job{} = job <- run.workflow.jobs,
        run.jobs[job.id].status == :waiting,
        Enum.all?(job.needs, &JobRun.finished?(run.jobs[&1])),
        do: job
  end

  def ready(%__MODULE__{}), do: []

  @doc "Returns the run with the job `id` changed by `change`."
  @spec update_job(t(), String.t(), (JobRun.t() -> JobRun.t())) :: t()
  def update_job(%__MODULE__{} = run, id, change),
    do: %{run | jobs: Map.update!(run.jobs, id, change)}

  @doc "Returns the run with the job `id` running, its earlier steps kept if it ran before."
  @spec start_job(t(), String.t(), DateTime.t()) :: t()
  def start_job(run, id, at),
    do: update_job(run, id, &%{&1 | status: :running, started_at: &1.started_at || at})

  @doc "Returns the run with the job `id` ended with `status`."
  @spec end_job(t(), String.t(), {JobRun.status(), map() | String.t() | nil}, DateTime.t()) :: t()
  def end_job(run, id, {status, outputs}, at) when is_map(outputs),
    do: update_job(run, id, &%{&1 | status: status, outputs: outputs, finished_at: at})

  def end_job(run, id, {status, error}, at),
    do: update_job(run, id, &%{&1 | status: status, error: error, finished_at: at})

  @doc """
  Returns the run with the job `id` running once for each of `combinations`, which all wait to
  start.
  """
  @spec start_matrix(t(), String.t(), [map()], DateTime.t()) :: t()
  def start_matrix(run, id, combinations, at) do
    update_job(run, id, fn job ->
      instances = Enum.map(combinations, &%JobRun{id: id, attempt: job.attempt, matrix: &1})
      %{job | status: :running, started_at: at, instances: instances}
    end)
  end

  @doc "Returns the run with the combination `n` of the job `id` running."
  @spec start_instance(t(), String.t(), non_neg_integer(), DateTime.t()) :: t()
  def start_instance(run, id, n, at),
    do: update_instance(run, id, n, &%{&1 | status: :running, started_at: at})

  @doc "Returns the run with the combination `n` of the job `id` ended. See `end_job/4`."
  @spec end_instance(t(), String.t(), non_neg_integer(), tuple(), DateTime.t()) :: t()
  def end_instance(run, id, n, {status, outputs}, at) when is_map(outputs),
    do: update_instance(run, id, n, &%{&1 | status: status, outputs: outputs, finished_at: at})

  def end_instance(run, id, n, {status, error}, at),
    do: update_instance(run, id, n, &%{&1 | status: status, error: error, finished_at: at})

  @doc "Returns the run with `step` added to the steps of the combination `n` of the job `id`."
  @spec add_instance_step(t(), String.t(), non_neg_integer(), StepRun.t()) :: t()
  def add_instance_step(run, id, n, %StepRun{} = step),
    do: update_instance(run, id, n, &%{&1 | steps: &1.steps ++ [step]})

  @doc """
  Returns the run with the job `id` ended once every combination of its matrix has ended. With
  `fail_fast`, a failed combination first cancels the combinations still waiting or running.
  """
  @spec settle(t(), String.t(), boolean(), DateTime.t()) :: t()
  def settle(run, id, fail_fast, at) do
    run
    |> cancel_instances(id, fail_fast, at)
    |> end_matrix(id, at)
  end

  @doc "Returns the indexes of the combinations of the job `id` that wait to start."
  @spec list_waiting(t(), String.t()) :: [non_neg_integer()]
  def list_waiting(run, id), do: list_instances(run, id, :waiting)

  @doc "Returns the indexes of the combinations of the job `id` that are running."
  @spec list_running(t(), String.t()) :: [non_neg_integer()]
  def list_running(run, id), do: list_instances(run, id, :running)

  defp list_instances(run, id, status) do
    for {%JobRun{status: ^status}, n} <- Enum.with_index(run.jobs[id].instances), do: n
  end

  defp update_instance(run, id, n, fun),
    do: update_job(run, id, &%{&1 | instances: List.update_at(&1.instances, n, fun)})

  defp cancel_instances(run, id, true, at) do
    if Enum.any?(run.jobs[id].instances, &(&1.status == :failure)),
      do:
        update_job(
          run,
          id,
          &%{&1 | instances: Enum.map(&1.instances, fn i -> cancel_job(i, at) end)}
        ),
      else: run
  end

  defp cancel_instances(run, _id, false, _at), do: run

  defp end_matrix(run, id, at) do
    %JobRun{instances: instances} = run.jobs[id]

    if Enum.all?(instances, &JobRun.finished?/1),
      do: end_job(run, id, {combine_status(instances), combine_outputs(instances)}, at),
      else: run
  end

  defp combine_status(instances) do
    statuses = Enum.map(instances, & &1.status)

    cond do
      :failure in statuses -> :failure
      :cancelled in statuses -> :cancelled
      true -> :success
    end
  end

  defp combine_outputs(instances), do: Enum.reduce(instances, %{}, &Map.merge(&2, &1.outputs))

  @doc "Returns the run with `step` added to the job `id`'s steps."
  @spec add_step(t(), String.t(), StepRun.t()) :: t()
  def add_step(run, id, %StepRun{} = step),
    do: update_job(run, id, &%{&1 | steps: &1.steps ++ [step]})

  @doc """
  Returns the run ended if every job has ended: `:failure` if a job failed without
  `continue-on-error`, and `:success` otherwise.
  """
  @spec conclude(t(), DateTime.t()) :: t()
  def conclude(%__MODULE__{status: :running} = run, at) do
    if Enum.all?(run.jobs, fn {_id, job} -> JobRun.finished?(job) end),
      do: %{run | status: describe_result(run), finished_at: at},
      else: run
  end

  def conclude(run, _at), do: run

  @doc "Returns the run cancelled, with every job that hasn't ended cancelled."
  @spec cancel(t(), DateTime.t()) :: t()
  def cancel(run, at) do
    jobs = Map.new(run.jobs, fn {id, job} -> {id, cancel_job(job, at)} end)
    %{run | jobs: jobs, status: :cancelled, finished_at: at}
  end

  defp cancel_job(%JobRun{} = job, at) do
    if JobRun.finished?(job) do
      job
    else
      instances = Enum.map(job.instances, &cancel_job(&1, at))
      %{job | status: :cancelled, finished_at: at, instances: instances}
    end
  end

  @doc """
  Returns the run running again from the jobs `ids`: those jobs and every job after them wait
  again, each with one more attempt and none of its earlier steps.
  """
  @spec rerun(t(), [String.t()]) :: t()
  def rerun(%__MODULE__{} = run, ids) do
    again = list_again(run, ids)

    sent_back =
      Map.reject(run.sent_back, fn {to, sent} -> to in again or sent["from"] in again end)

    %{run_again(run, again) | sent_back: sent_back}
  end

  @doc """
  Returns the run with the work of the job `from` sent back to the job its `send-back` names, with
  `feedback`: that job and every job after it wait to run again. When that job has run
  `max-iterations` times, `from` fails instead.
  """
  @spec send_back(t(), String.t(), String.t() | nil, DateTime.t()) :: t()
  def send_back(%__MODULE__{} = run, from, feedback, at) do
    {:ok, %Job{send_back: %SendBack{to: to, max_iterations: most}}} =
      Workflow.fetch_job(run.workflow, from)

    iteration = get_in(run.sent_back, [to, "iteration"]) || 1

    if iteration < most do
      again = run_again(run, list_again(run, [to]))
      sent = %{"from" => from, "feedback" => feedback, "iteration" => iteration + 1}
      %{again | sent_back: Map.put(run.sent_back, to, sent)}
    else
      why =
        "#{to} ran #{most} times, the most max-iterations allows, and #{from} still sends it back."

      end_job(run, from, {:failure, why}, at)
    end
  end

  @doc "Returns the IDs of the jobs that failed or were cancelled."
  @spec find_failed(t()) :: [String.t()]
  def find_failed(%__MODULE__{jobs: jobs}),
    do: for({id, %JobRun{status: status}} <- jobs, status in [:failure, :cancelled], do: id)

  defp list_again(run, ids) do
    ids
    |> Enum.flat_map(&[&1 | Workflow.downstream(run.workflow, &1)])
    |> Enum.uniq()
  end

  defp run_again(run, again) do
    jobs = Enum.reduce(again, run.jobs, &Map.update!(&2, &1, fn job -> reset(job) end))
    %{run | jobs: jobs, status: :running, finished_at: nil}
  end

  defp reset(%JobRun{} = job) do
    %JobRun{id: job.id, attempt: job.attempt + 1}
  end

  defp describe_result(run) do
    failed? =
      Enum.any?(run.workflow.jobs, fn %Job{} = job ->
        run.jobs[job.id].status == :failure and not job.continue_on_error
      end)

    if failed?, do: :failure, else: :success
  end
end
