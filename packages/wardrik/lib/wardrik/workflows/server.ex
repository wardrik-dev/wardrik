defmodule Wardrik.Workflows.Server do
  @moduledoc false

  use DurableServer, vsn: 1

  alias Wardrik.Workflow.Job
  alias Wardrik.Workflows.Contexts
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.Steps

  require Logger

  @impl DurableServer
  def dump_state(%{run: run}), do: %{"id" => run.id}
  def dump_state(%{id: id}), do: %{"id" => id}

  @impl DurableServer
  def load_state(_vsn, %{"id" => id}), do: %{id: id}

  @impl DurableServer
  def init(%{id: id}, %{wardrik: wardrik}) do
    Process.flag(:trap_exit, true)
    run = Records.get(wardrik, id)
    send(self(), :advance)
    {:ok, %{wardrik: wardrik, run: run, tasks: %{}}, permanent: true}
  end

  @impl DurableServer
  def handle_call({:step, id, attempt, step_run}, _from, state) do
    case state.run.jobs[id] do
      %JobRun{attempt: ^attempt, status: :running} ->
        run = Run.add_step(state.run, id, step_run)
        {:reply, :ok, save(%{state | run: run})}

      _other ->
        {:reply, :ok, state}
    end
  end

  def handle_call(:cancel, _from, state) do
    Enum.each(state.tasks, fn {_ref, {task, _id}} -> Task.shutdown(task, :brutal_kill) end)
    run = Run.cancel(state.run, now())
    state = %{state | run: run, tasks: %{}}
    release(state)
    {:stop, :delete, {:ok, run}, save(state)}
  end

  @impl DurableServer
  def handle_info(:advance, %{run: %Run{status: :running}} = state) do
    state
    |> resume_running()
    |> advance()
  end

  def handle_info(:advance, state), do: {:stop, :delete, state}

  def handle_info({ref, ending}, state) when is_map_key(state.tasks, ref) do
    Process.demonitor(ref, [:flush])
    {{_task, id}, tasks} = Map.pop(state.tasks, ref)
    end_job(%{state | tasks: tasks}, id, ending)
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state)
      when is_map_key(state.tasks, ref) do
    {{_task, id}, tasks} = Map.pop(state.tasks, ref)
    Logger.error("The job #{id} of the workflow run #{state.run.id} crashed: #{inspect(reason)}")
    end_job(%{state | tasks: tasks}, id, {:failure, "The job stopped unexpectedly."})
  end

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  defp end_job(state, id, {:send_back, feedback}) do
    run = Run.send_back(state.run, id, feedback, now())
    :telemetry.execute([:wardrik, :workflow, :job, :sent_back], %{}, send_back_metadata(run, id))
    advance(stop_reset(%{state | run: run}))
  end

  defp end_job(state, id, ending) do
    run = Run.end_job(state.run, id, ending, now())
    :telemetry.execute([:wardrik, :workflow, :job, :stop], %{}, job_metadata(run, id))
    advance(%{state | run: run})
  end

  defp stop_reset(state) do
    {reset, kept} =
      Enum.split_with(state.tasks, fn {_ref, {_task, id}} ->
        state.run.jobs[id].status == :waiting
      end)

    Enum.each(reset, fn {_ref, {task, _id}} -> Task.shutdown(task, :brutal_kill) end)
    %{state | tasks: Map.new(kept)}
  end

  defp resume_running(state) do
    for {id, %JobRun{status: :running}} <- state.run.jobs, reduce: state do
      state -> start_task(state, id)
    end
  end

  defp advance(state) do
    case Run.ready(state.run) do
      [] -> finish(state)
      ready -> advance(Enum.reduce(ready, state, &begin/2))
    end
  end

  defp begin(%Job{} = job, state) do
    contexts = Contexts.for_job(state.run, job)

    if Contexts.run?(job.if, contexts) do
      run = Run.start_job(state.run, job.id, now())
      start_task(save(%{state | run: run}), job.id)
    else
      run = Run.end_job(state.run, job.id, {:skipped, %{}}, now())
      save(%{state | run: run})
    end
  end

  defp start_task(state, id) do
    {:ok, %Job{} = job} = Wardrik.Workflow.fetch_job(state.run.workflow, id)
    server = self()
    attempt = state.run.jobs[id].attempt
    run = state.run

    opts = [
      scope: scope(state),
      runner: state.wardrik.runners[job.runs_on],
      keys: state.wardrik.key_source,
      report: &GenServer.call(server, {:step, id, attempt, &1}, :infinity)
    ]

    task =
      state.wardrik
      |> Wardrik.Workflows.tasks()
      |> Task.Supervisor.async(Steps, :run, [run, job, opts])

    %{state | tasks: Map.put(state.tasks, task.ref, {task, id})}
  end

  defp finish(state) do
    run = Run.conclude(state.run, now())
    state = %{state | run: run}

    if run.status == :running do
      {:noreply, save(state)}
    else
      release(state)
      :telemetry.execute([:wardrik, :workflow, :run, :stop], %{}, run_metadata(run))
      {:stop, :delete, save(state)}
    end
  end

  defp release(state) do
    state.run.workflow.jobs
    |> Enum.filter(&(&1.runs_on != nil))
    |> Enum.uniq_by(& &1.runs_on)
    |> Enum.each(&release_machine(state, &1))
  end

  defp release_machine(state, job) do
    machine = Steps.machine(state.run, job)

    case Wardrik.Runner.release(state.wardrik.runners[job.runs_on], machine) do
      :ok -> :ok
      {:error, why} -> Logger.warning("The machine #{machine} wasn't released: #{why}")
    end
  end

  defp save(state) do
    :ok = Records.put(state.wardrik, state.run)
    Wardrik.Workflows.notify(state.wardrik, state.run)
    state
  end

  defp scope(state) do
    run = state.run
    Wardrik.as(state.wardrik.name, run.principal, actor: {:workflow, run.id})
  end

  defp run_metadata(run),
    do: %{run_id: run.id, workflow: run.workflow.name, status: run.status}

  defp send_back_metadata(run, id) do
    {:ok, %Job{send_back: send_back}} = Wardrik.Workflow.fetch_job(run.workflow, id)
    sent = run.sent_back[send_back.to]

    %{
      run_id: run.id,
      workflow: run.workflow.name,
      job: id,
      to: send_back.to,
      iteration: sent && sent["iteration"]
    }
  end

  defp job_metadata(run, id),
    do: %{run_id: run.id, workflow: run.workflow.name, job: id, status: run.jobs[id].status}

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
