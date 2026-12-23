defmodule Wardrik.Workflows.Server do
  @moduledoc false

  use DurableServer, vsn: 1

  alias Wardrik.Workflow.Job
  alias Wardrik.Workflow.Strategy
  alias Wardrik.Workflows.Contexts
  alias Wardrik.Workflows.Engine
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
  def handle_call({:step, target, attempt, step_run}, _from, state) do
    if running?(state.run, target, attempt),
      do: {:reply, :ok, save(%{state | run: add_step(state.run, target, step_run)})},
      else: {:reply, :ok, state}
  end

  def handle_call(:cancel, _from, state) do
    Enum.each(state.tasks, fn {_ref, {task, _id}} -> Task.shutdown(task, :brutal_kill) end)
    run = Run.cancel(state.run, now())
    state = %{state | run: run, tasks: %{}}
    release(state)
    state = save(state)
    :ok = Engine.settle(state.wardrik, run)
    {:stop, :delete, {:ok, run}, state}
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

    Logger.error(
      "The job #{inspect(id)} of the workflow run #{state.run.id} crashed: #{inspect(reason)}"
    )

    end_job(%{state | tasks: tasks}, id, {:failure, "The job stopped unexpectedly."})
  end

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  defp end_job(state, {id, _n}, {:send_back, feedback}),
    do: end_job(state, id, {:send_back, feedback})

  defp end_job(state, id, {:send_back, feedback}) do
    run = Run.send_back(state.run, id, feedback, now())
    :telemetry.execute([:wardrik, :workflow, :job, :sent_back], %{}, send_back_metadata(run, id))
    advance(stop_stale(%{state | run: run}))
  end

  defp end_job(state, {id, n}, ending) do
    {:ok, %Job{strategy: strategy}} = Wardrik.Workflow.fetch_job(state.run.workflow, id)

    run =
      state.run
      |> Run.end_instance(id, n, ending, now())
      |> Run.settle(id, strategy.fail_fast, now())

    if JobRun.finished?(run.jobs[id]),
      do: :telemetry.execute([:wardrik, :workflow, :job, :stop], %{}, job_metadata(run, id))

    %{state | run: run}
    |> stop_stale()
    |> fill(id)
    |> advance()
  end

  defp end_job(state, id, ending) do
    run = Run.end_job(state.run, id, ending, now())
    :telemetry.execute([:wardrik, :workflow, :job, :stop], %{}, job_metadata(run, id))
    advance(%{state | run: run})
  end

  defp stop_stale(state) do
    {stale, kept} =
      Enum.split_with(state.tasks, fn {_ref, {_task, target}} ->
        not running?(state.run, target)
      end)

    Enum.each(stale, fn {_ref, {task, _target}} -> Task.shutdown(task, :brutal_kill) end)
    %{state | tasks: Map.new(kept)}
  end

  defp running?(run, {id, n}) do
    case Enum.at(run.jobs[id].instances, n) do
      %JobRun{status: :running} -> run.jobs[id].status == :running
      _other -> false
    end
  end

  defp running?(run, id), do: run.jobs[id].status == :running

  defp running?(run, {id, _n} = target, attempt),
    do: run.jobs[id].attempt == attempt and running?(run, target)

  defp running?(run, id, attempt), do: run.jobs[id].attempt == attempt and running?(run, id)

  defp add_step(run, {id, n}, step_run), do: Run.add_instance_step(run, id, n, step_run)
  defp add_step(run, id, step_run), do: Run.add_step(run, id, step_run)

  defp resume_running(state) do
    for {id, %JobRun{status: :running}} <- state.run.jobs, reduce: state do
      state -> resume_job(state, id)
    end
  end

  defp resume_job(state, id) do
    case Wardrik.Workflow.fetch_job(state.run.workflow, id) do
      {:ok, %Job{strategy: nil}} ->
        start_task(state, id)

      {:ok, %Job{}} ->
        state.run
        |> Run.list_running(id)
        |> Enum.reduce(state, &start_task(&2, {id, &1}))
        |> fill(id)
    end
  end

  defp fill(state, id) do
    {:ok, %Job{strategy: strategy}} = Wardrik.Workflow.fetch_job(state.run.workflow, id)
    fill_with(state, id, strategy)
  end

  defp fill_with(state, _id, nil), do: state

  defp fill_with(state, id, strategy) do
    running = length(Run.list_running(state.run, id))
    room = room(strategy.max_parallel, running)

    state.run
    |> Run.list_waiting(id)
    |> Enum.take(room)
    |> Enum.reduce(state, fn n, state ->
      run = Run.start_instance(state.run, id, n, now())
      start_task(%{state | run: run}, {id, n})
    end)
    |> save()
  end

  defp room(nil, _running), do: 256
  defp room(most, running), do: max(most - running, 0)

  defp advance(state) do
    case Run.ready(state.run) do
      [] -> finish(state)
      ready -> advance(Enum.reduce(ready, state, &begin/2))
    end
  end

  defp begin(%Job{} = job, state) do
    contexts = Contexts.for_job(state.run, job)

    if Contexts.run?(job.if, contexts) do
      start_job(state, job, contexts)
    else
      run = Run.end_job(state.run, job.id, {:skipped, %{}}, now())
      save(%{state | run: run})
    end
  end

  defp start_job(state, %Job{strategy: nil} = job, _contexts) do
    run = Run.start_job(state.run, job.id, now())
    start_task(save(%{state | run: run}), job.id)
  end

  defp start_job(state, %Job{strategy: strategy} = job, contexts) do
    case Strategy.combine(strategy, contexts) do
      {:ok, combinations} ->
        run = Run.start_matrix(state.run, job.id, combinations, now())
        fill(%{state | run: run}, job.id)

      {:error, why} ->
        run = Run.end_job(state.run, job.id, {:failure, why}, now())
        save(%{state | run: run})
    end
  end

  defp start_task(state, target) do
    {id, instance} = split_target(target)
    {:ok, %Job{} = job} = Wardrik.Workflow.fetch_job(state.run.workflow, id)
    server = self()
    attempt = state.run.jobs[id].attempt
    run = state.run

    opts = [
      scope: scope(state),
      runner: state.wardrik.runners[job.runs_on],
      keys: state.wardrik.key_source,
      instance: instance,
      report: &GenServer.call(server, {:step, target, attempt, &1}, :infinity)
    ]

    task =
      state.wardrik
      |> Engine.tasks()
      |> Task.Supervisor.async(Steps, :run, [run, job, opts])

    %{state | tasks: Map.put(state.tasks, task.ref, {task, target})}
  end

  defp split_target({id, n}), do: {id, n}
  defp split_target(id), do: {id, nil}

  defp finish(state) do
    run = Run.conclude(state.run, now())
    state = %{state | run: run}

    if run.status == :running do
      {:noreply, save(state)}
    else
      release(state)
      :telemetry.execute([:wardrik, :workflow, :run, :stop], %{}, run_metadata(run))
      state = save(state)
      :ok = Engine.settle(state.wardrik, run)
      {:stop, :delete, state}
    end
  end

  defp release(state) do
    state.run.workflow.jobs
    |> Enum.filter(&(&1.runs_on != nil))
    |> Enum.flat_map(&list_machines(state.run, &1))
    |> Enum.uniq_by(&elem(&1, 1))
    |> Enum.each(&release_machine(state, &1))
  end

  defp list_machines(run, %Job{strategy: nil} = job), do: [{job, Steps.machine(run, job, nil)}]

  defp list_machines(run, job) do
    count = length(run.jobs[job.id].instances)
    for n <- Range.new(0, count - 1, 1), do: {job, Steps.machine(run, job, n)}
  end

  defp release_machine(state, {job, machine}) do
    case Wardrik.Runner.release(state.wardrik.runners[job.runs_on], machine) do
      :ok -> :ok
      {:error, why} -> Logger.warning("The machine #{machine} wasn't released: #{why}")
    end
  end

  defp save(state) do
    :ok = Records.put(state.wardrik, state.run)
    Engine.notify(state.wardrik, state.run)
    state
  end

  defp scope(state) do
    run = state.run
    scope = Wardrik.as(state.wardrik.name, run.principal, actor: {:workflow, run.id})
    %{scope | labels: list_labels(run)}
  end

  defp list_labels(%Run{trigger: "webhook"}), do: ["outside"]
  defp list_labels(%Run{}), do: []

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

  defp now, do: DateTime.truncate(DateTime.utc_now(), :millisecond)
end
