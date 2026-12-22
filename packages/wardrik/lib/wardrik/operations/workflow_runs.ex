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
      "owner" => run.owner,
      "workflow" => run.workflow.name,
      "status" => Atom.to_string(run.status),
      "principal" => run.principal.id,
      "inputs" => run.inputs,
      "event" => run.event,
      "started_at" => show_time(run.started_at),
      "finished_at" => show_time(run.finished_at)
    }
  end

  defp show_graph(%Run{} = run, %Job{} = job) do
    run.jobs
    |> Map.fetch!(job.id)
    |> show_job()
    |> Map.merge(%{
      "name" => job.name,
      "needs" => job.needs,
      "send_back" => show_send_back(job.send_back),
      "sent_back" => show_sent_back(run.sent_back[job.id])
    })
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
      "log" => step.log
    }
  end

  defp show_time(nil), do: nil
  defp show_time(%DateTime{} = time), do: DateTime.to_iso8601(time)
end
