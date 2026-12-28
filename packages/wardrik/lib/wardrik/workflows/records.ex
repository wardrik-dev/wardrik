defmodule Wardrik.Workflows.Records do
  @moduledoc false

  @behaviour Wardrik.Format

  alias Wardrik.Principal
  alias Wardrik.Workflow
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun

  @impl Wardrik.Format
  def version, do: 2

  @impl Wardrik.Format
  def dump(%Run{} = run) do
    %{
      "id" => run.id,
      "title" => run.title,
      "status" => Atom.to_string(run.status),
      "workflow" => run.source,
      "owner" => run.owner,
      "principal" => run.principal.id,
      "inputs" => run.inputs,
      "event" => run.event,
      "trigger" => run.trigger,
      "group" => run.group,
      "jobs" => Map.new(run.jobs, fn {id, job} -> {id, dump_job(job)} end),
      "sent_back" => run.sent_back,
      "started_at" => DateTime.to_iso8601(run.started_at),
      "finished_at" => dump_time(run.finished_at)
    }
  end

  @impl Wardrik.Format
  def load(1, record) do
    with {:ok, workflow} <- Workflow.decode(record["workflow"]) do
      record = Map.put(record, "title", workflow.name)
      load(2, record)
    end
  end

  def load(2, record) do
    with {:ok, workflow} <- Workflow.decode(record["workflow"]) do
      run = %Run{
        id: record["id"],
        title: record["title"],
        status: String.to_existing_atom(record["status"]),
        workflow: workflow,
        source: record["workflow"],
        owner: record["owner"],
        principal: load_principal(record["principal"]),
        inputs: record["inputs"],
        event: record["event"],
        trigger: record["trigger"],
        group: record["group"],
        jobs: Map.new(record["jobs"], fn {id, job} -> {id, load_job(id, job)} end),
        sent_back: record["sent_back"],
        started_at: load_time(record["started_at"]),
        finished_at: load_time(record["finished_at"])
      }

      {:ok, run}
    end
  end

  @doc "Keeps `run`, and remembers whether it's still running."
  @spec put(Wardrik.t(), Run.t()) :: :ok
  def put(wardrik, %Run{} = run) do
    {:ok, _vsn} =
      wardrik
      |> runs()
      |> Wardrik.Store.put(run.id, run)

    wardrik
    |> markers()
    |> mark_running(run)
  end

  @doc "Returns the run `id`, or `nil`."
  @spec get(Wardrik.t(), String.t()) :: Run.t() | nil
  def get(wardrik, id) do
    wardrik
    |> runs()
    |> Wardrik.Store.get(id)
  end

  @doc "Returns every run, the newest first."
  @spec list(Wardrik.t()) :: [Run.t()]
  def list(wardrik) do
    wardrik
    |> runs()
    |> Wardrik.Store.entries()
    |> Enum.map(&elem(&1, 1))
    |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
  end

  @doc "Deletes the run `run_id`, and the outputs that agents gave its steps."
  @spec delete(Wardrik.t(), String.t()) :: :ok | {:error, term()}
  def delete(wardrik, run_id) do
    results = results(wardrik)

    deleted =
      for key <- Wardrik.Store.keys(results, run_id <> "/"),
          do: Wardrik.Store.delete(results, key)

    markers = markers(wardrik)
    runs = runs(wardrik)

    with :ok <- Enum.find(deleted, :ok, &match?({:error, _reason}, &1)),
         :ok <- Wardrik.Store.delete(markers, run_id),
         do: Wardrik.Store.delete(runs, run_id)
  end

  @doc "Returns the IDs of the runs still running or pending."
  @spec running(Wardrik.t()) :: [String.t()]
  def running(wardrik) do
    wardrik
    |> markers()
    |> Wardrik.Store.keys()
  end

  defp runs(%{store: store}) do
    store
    |> Wardrik.Store.scope("wardrik_workflows")
    |> Wardrik.Store.scope("runs", format: __MODULE__)
  end

  defp markers(%{store: store}) do
    store
    |> Wardrik.Store.scope("wardrik_workflows")
    |> Wardrik.Store.scope("running")
  end

  @doc "Keeps the outputs an agent gave the step attempt `key`."
  @spec put_result(Wardrik.t(), String.t(), map()) :: :ok
  def put_result(wardrik, key, outputs) do
    {:ok, _vsn} =
      wardrik
      |> results()
      |> Wardrik.Store.put(key, outputs)

    :ok
  end

  @doc "Returns the outputs an agent gave the step attempt `key`, or `nil`."
  @spec get_result(Wardrik.t(), String.t()) :: map() | nil
  def get_result(wardrik, key) do
    wardrik
    |> results()
    |> Wardrik.Store.get(key)
  end

  defp results(%{store: store}) do
    store
    |> Wardrik.Store.scope("wardrik_workflows")
    |> Wardrik.Store.scope("results")
  end

  defp mark_running(store, %Run{status: status, id: id}) when status in [:running, :pending] do
    {:ok, _vsn} = Wardrik.Store.put(store, id, %{})
    :ok
  end

  defp mark_running(store, %Run{id: id}), do: Wardrik.Store.delete(store, id)

  defp dump_job(%JobRun{} = job) do
    %{
      "status" => Atom.to_string(job.status),
      "attempt" => job.attempt,
      "steps" => Enum.map(job.steps, &dump_step/1),
      "outputs" => job.outputs,
      "error" => job.error,
      "matrix" => job.matrix,
      "instances" => Enum.map(job.instances, &dump_job/1),
      "started_at" => dump_time(job.started_at),
      "finished_at" => dump_time(job.finished_at)
    }
  end

  defp load_job(id, job) do
    %JobRun{
      id: id,
      status: String.to_existing_atom(job["status"]),
      attempt: job["attempt"],
      steps: Enum.map(job["steps"], &load_step/1),
      outputs: job["outputs"],
      error: job["error"],
      matrix: job["matrix"],
      instances: Enum.map(job["instances"], &load_job(id, &1)),
      started_at: load_time(job["started_at"]),
      finished_at: load_time(job["finished_at"])
    }
  end

  defp dump_step(%StepRun{} = step) do
    %{
      "id" => step.id,
      "name" => step.name,
      "outcome" => Atom.to_string(step.outcome),
      "conclusion" => Atom.to_string(step.conclusion),
      "outputs" => step.outputs,
      "summary" => step.summary,
      "log" => step.log,
      "usage" => step.usage,
      "started_at" => dump_time(step.started_at),
      "finished_at" => dump_time(step.finished_at)
    }
  end

  defp load_step(step) do
    %StepRun{
      id: step["id"],
      name: step["name"],
      outcome: String.to_existing_atom(step["outcome"]),
      conclusion: String.to_existing_atom(step["conclusion"]),
      outputs: step["outputs"],
      summary: step["summary"],
      log: step["log"],
      usage: step["usage"],
      started_at: load_time(step["started_at"]),
      finished_at: load_time(step["finished_at"])
    }
  end

  defp load_principal(id), do: %Principal{id: id}

  defp dump_time(nil), do: nil
  defp dump_time(%DateTime{} = at), do: DateTime.to_iso8601(at)

  defp load_time(nil), do: nil

  defp load_time(text) do
    {:ok, at, _offset} = DateTime.from_iso8601(text)
    at
  end
end
