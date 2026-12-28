defmodule Wardrik.Operations.WorkflowRuns do
  @moduledoc false

  alias Wardrik.Error
  alias Wardrik.Scope
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflow.SendBack
  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun

  @limit 100

  @doc "Lists the runs of the owner's workflow `\"name\"`, newest first, without their jobs."
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, %{"owner" => owner, "name" => name} = input) do
    runs =
      wardrik
      |> Engine.list()
      |> Enum.filter(&(&1.owner == owner and &1.workflow.name == name))
      |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
      |> Enum.take(Map.get(input, "limit", @limit))
      |> Enum.map(&summarize/1)

    {:ok, %{"runs" => runs}}
  end

  @doc "Returns the owner's run `\"run\"`, with each job and step."
  @spec get(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def get(%Scope{wardrik: wardrik}, %{"owner" => owner, "run" => id}) do
    with {:ok, run} <- fetch(wardrik, owner, id), do: {:ok, show(run)}
  end

  @doc """
  Returns the owner's run `"run"` as a stream: the run as it is, then the run again each time it
  changes. The stream doesn't end when the run ends, because running its jobs again changes the
  same run.
  """
  @spec follow(Scope.t(), map()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def follow(%Scope{wardrik: wardrik}, %{"owner" => owner, "run" => id}) do
    with {:ok, _run} <- fetch(wardrik, owner, id) do
      {:ok, Stream.resource(fn -> watch(wardrik, id) end, &take_change/1, fn _id -> :ok end)}
    end
  end

  defp watch(wardrik, id) do
    :ok = Engine.subscribe(wardrik, id)
    {:ok, run} = Engine.fetch(wardrik, id)
    {:first, run}
  end

  defp take_change({:first, run}), do: {[{show(run), nil}], run.id}

  defp take_change(id) do
    receive do
      {Engine, %Run{id: ^id} = run} -> {[{show(run), nil}], id}
    end
  end

  @doc "Cancels the owner's run `\"run\"`. A run that has ended stays as it is."
  @spec cancel(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def cancel(%Scope{wardrik: wardrik}, %{"owner" => owner, "run" => id}) do
    with {:ok, _run} <- fetch(wardrik, owner, id),
         {:ok, run} <- Engine.cancel(wardrik, id),
         do: {:ok, show(run)}
  end

  @doc """
  Runs the jobs `"jobs"` of the owner's ended run `"run"` again, or its failed jobs.
  """
  @spec rerun(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def rerun(%Scope{wardrik: wardrik}, %{"owner" => owner, "run" => id} = input) do
    with {:ok, _run} <- fetch(wardrik, owner, id),
         {:ok, run} <- Engine.rerun(wardrik, id, jobs: input["jobs"]),
         do: {:ok, show(run)}
  end

  @doc "Returns `run` as the operations give it, with each job after the jobs that it needs."
  @spec show(Run.t()) :: map()
  def show(%Run{} = run) do
    jobs = Enum.map(run.workflow.jobs, &show_graph(run, &1))

    run
    |> summarize()
    |> Map.put("jobs", jobs)
  end

  defp fetch(wardrik, owner, id) do
    case Engine.fetch(wardrik, id) do
      {:ok, %Run{owner: ^owner} = run} -> {:ok, run}
      _other -> {:error, Error.new(:not_found, "#{owner} has no workflow run #{id}.")}
    end
  end

  defp summarize(%Run{} = run) do
    %{
      "id" => run.id,
      "title" => run.title,
      "owner" => run.owner,
      "workflow" => run.workflow.name,
      "status" => Atom.to_string(run.status),
      "principal" => run.principal.id,
      "inputs" => run.inputs,
      "event" => run.event,
      "trigger" => run.trigger,
      "group" => run.group,
      "started_at" => show_time(run.started_at),
      "finished_at" => show_time(run.finished_at)
    }
  end

  defp show_graph(%Run{} = run, %Job{} = job) do
    shown =
      run.jobs
      |> Map.fetch!(job.id)
      |> show_job()

    job
    |> show_plan()
    |> Map.merge(shown)
    |> Map.put("sent_back", show_sent_back(run.sent_back[job.id]))
  end

  @doc """
  Returns `job` as a workflow's definition gives it: its name, the jobs that it needs, its `if`
  condition, its send-back, and the `id` and `name` of each step. A run's job adds the run's state
  over these fields, and replaces `"steps"` with the steps that ran.
  """
  @spec show_plan(Job.t()) :: map()
  def show_plan(%Job{} = job) do
    %{
      "id" => job.id,
      "name" => job.name,
      "needs" => job.needs,
      "if" => job.if.text,
      "send_back" => show_send_back(job.send_back),
      "steps" => Enum.map(job.steps, &%{"id" => &1.id, "name" => &1.name})
    }
  end

  defp show_send_back(nil), do: nil

  defp show_send_back(%SendBack{to: to, max_iterations: max}),
    do: %{"to" => to, "max_iterations" => max}

  defp show_sent_back(nil), do: nil

  defp show_sent_back(%{"from" => from, "iteration" => iteration}),
    do: %{"from" => from, "iteration" => iteration}

  defp show_job(%JobRun{instances: []} = job), do: show_instance(job)

  defp show_job(%JobRun{instances: instances} = job) do
    job
    |> show_instance()
    |> Map.put("instances", Enum.map(instances, &show_instance/1))
  end

  defp show_instance(%JobRun{} = job) do
    %{
      "id" => job.id,
      "status" => Atom.to_string(job.status),
      "attempt" => job.attempt,
      "error" => job.error,
      "matrix" => job.matrix,
      "steps" => Enum.map(job.steps, &show_step/1),
      "outputs" => job.outputs,
      "started_at" => show_time(job.started_at),
      "finished_at" => show_time(job.finished_at)
    }
  end

  defp show_step(%StepRun{} = step) do
    %{
      "id" => step.id,
      "name" => step.name,
      "outcome" => Atom.to_string(step.outcome),
      "conclusion" => Atom.to_string(step.conclusion),
      "outputs" => step.outputs,
      "summary" => step.summary,
      "log" => step.log,
      "usage" => step.usage,
      "started_at" => show_time(step.started_at),
      "finished_at" => show_time(step.finished_at)
    }
  end

  defp show_time(nil), do: nil
  defp show_time(%DateTime{} = time), do: DateTime.to_iso8601(time)
end
