defmodule Wardrik.Operations.WorkflowStats do
  @moduledoc false

  alias Wardrik.Scope
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun

  @window 50

  @doc """
  Returns how the newest 50 ended runs of the owner's workflow `"name"` went: for the workflow,
  each of its jobs and each of their steps, how many ran, how many succeeded and how long they
  took. Jobs also say how often their work was sent back, and steps the tokens and cost their
  agents used.
  """
  @spec stats(Scope.t(), map()) :: {:ok, map()}
  def stats(%Scope{wardrik: wardrik}, %{"owner" => owner, "name" => name}) do
    runs =
      wardrik
      |> Engine.list()
      |> Enum.filter(
        &(&1.owner == owner and &1.workflow.name == name and &1.status not in [:running, :pending])
      )
      |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
      |> Enum.take(@window)

    {:ok, describe(name, runs)}
  end

  defp describe(name, runs) do
    %{
      "workflow" => name,
      "runs" => length(runs),
      "success" => Enum.count(runs, &(&1.status == :success)),
      "duration_ms" => spread_durations(runs),
      "jobs" => describe_jobs(runs)
    }
  end

  defp describe_jobs([]), do: []

  defp describe_jobs([%Run{workflow: workflow} | _older] = runs),
    do: Enum.map(workflow.jobs, &describe_job(&1, runs))

  defp describe_job(%Job{id: id} = job, runs) do
    ran = Enum.filter(runs, &ended?(&1.jobs[id]))
    job_runs = Enum.map(ran, & &1.jobs[id])

    %{
      "id" => id,
      "name" => job.name,
      "runs" => length(job_runs),
      "success" => Enum.count(job_runs, &(&1.status == :success)),
      "duration_ms" => spread_durations(job_runs),
      "sent_back" => Enum.count(ran, &Map.has_key?(&1.sent_back, id)),
      "iterations" => spread_iterations(ran, id),
      "steps" => describe_steps(job_runs)
    }
  end

  defp ended?(%JobRun{status: status}), do: status in [:success, :failure]
  defp ended?(nil), do: false

  defp spread_iterations(runs, id) do
    runs
    |> Enum.map(&count_iterations(&1, id))
    |> spread()
  end

  defp count_iterations(%Run{sent_back: sent_back}, id),
    do: get_in(sent_back, [id, "iteration"]) || 1

  defp describe_steps(job_runs) do
    steps = Enum.flat_map(job_runs, &list_steps/1)
    by_id = Enum.group_by(steps, & &1.id)

    steps
    |> Enum.map(& &1.id)
    |> Enum.uniq()
    |> Enum.map(&describe_step(Map.fetch!(by_id, &1)))
  end

  defp list_steps(%JobRun{instances: [], steps: steps}), do: steps
  defp list_steps(%JobRun{instances: instances}), do: Enum.flat_map(instances, & &1.steps)

  defp describe_step([%StepRun{} = newest | _older] = steps) do
    ran = Enum.reject(steps, &(&1.outcome == :skipped))

    %{
      "id" => newest.id,
      "name" => newest.name,
      "runs" => length(ran),
      "success" => Enum.count(ran, &(&1.outcome == :success)),
      "duration_ms" => spread_durations(ran),
      "usage" => add_usage(ran)
    }
  end

  defp add_usage(steps) do
    steps
    |> Enum.map(& &1.usage)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(nil, &sum_usage/2)
  end

  defp sum_usage(usage, nil), do: usage
  defp sum_usage(usage, sum), do: Map.merge(sum, usage, fn _key, one, other -> one + other end)

  defp spread_durations(ran) do
    ran
    |> Enum.map(&measure/1)
    |> Enum.reject(&is_nil/1)
    |> spread()
  end

  defp measure(%{started_at: %DateTime{} = from, finished_at: %DateTime{} = to}),
    do: DateTime.diff(to, from, :millisecond)

  defp measure(_unfinished), do: nil

  defp spread([]), do: nil

  defp spread(values) do
    sorted = Enum.sort(values)
    %{"p50" => rank(sorted, 50), "p95" => rank(sorted, 95)}
  end

  defp rank(sorted, percent) do
    index = ceil(length(sorted) * percent / 100) - 1
    Enum.at(sorted, index)
  end
end
