defmodule Wardrik.Workflows.Engine do
  @moduledoc """
  Runs workflows. See `Wardrik.Workflow` for how one is written.

  To save and run workflows in your app, use `Wardrik.Workflows` and `Wardrik.WorkflowRuns`, which
  check permissions and are built on this module. [Run workflows](workflows.md) shows them.

      {:ok, run} = Wardrik.Workflows.Engine.start(scope, fields, inputs: %{"issue" => "42"})
      :ok = Wardrik.Workflows.Engine.subscribe(MyApp.AgentRuntime, run.id)

      receive do
        {Wardrik.Workflows.Engine, %Wardrik.Workflows.Run{status: status}} when status != :running -> status
      end

    * A run acts for the principal of the scope that starts it, with actor `{:workflow, run_id}`.
    * Each run has one process in the cluster. Each change to a run is kept before the next step
      starts. After a restart or a crash, the run carries on: a job carries on from the step it was
      in, and that step runs again with the same key, so a runner gives back the same result
      instead of running it twice.
    * Jobs run as soon as every job they need has ended, so jobs that don't need each other run at
      the same time.
    * A job's `run:` steps run on the runner that its `runs-on` names, from Wardrik's `:runners`.
      The jobs of one run with the same `runs-on` share one machine, which is released when the
      run ends.
    * A run that's cancelled stops its jobs where they are. A command already running on a machine
      may run on until the machine is released.
    * A job's crash fails that job, and no other.
    * A run of a workflow with `concurrency` waits as `:pending` while another run of its group
      runs. Each group has one process in the cluster, which decides which run of the group runs
      next. See `Wardrik.Workflow.Concurrency`.

  ## Telemetry

    * `[:wardrik, :workflow, :job, :stop]` when a job ends. Metadata: `:run_id`, `:workflow`,
      `:job` and `:status`.
    * `[:wardrik, :workflow, :job, :sent_back]` when a job sends work back. Metadata: `:run_id`,
      `:workflow`, `:job`, `:to` and `:iteration`, the time `to` runs next.
    * `[:wardrik, :workflow, :run, :stop]` when a run ends. Metadata: `:run_id`, `:workflow` and
      `:status`.
  """

  use Supervisor

  alias Wardrik.Error
  alias Wardrik.Instance
  alias Wardrik.Workflow
  alias Wardrik.Workflow.Concurrency
  alias Wardrik.Workflows.ConcurrencyGroup
  alias Wardrik.Workflows.Keeper
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.Server

  @stopping 5_000

  @doc false
  @spec start_link(Wardrik.t()) :: Supervisor.on_start()
  def start_link(%Wardrik{} = wardrik),
    do: Supervisor.start_link(__MODULE__, wardrik, name: Module.concat(wardrik.name, Workflows))

  @impl Supervisor
  def init(wardrik) do
    servers =
      [
        name: servers(wardrik),
        prefix: "workflows/",
        backend: wardrik.backend,
        init_info: %{wardrik: wardrik}
      ]
      |> WardrikCore.Backends.Prefixed.options()
      |> DurableServer.Supervisor.child_spec()

    triggers =
      {Wardrik.Triggers,
       [
         name: triggers(wardrik),
         store: Wardrik.Store.scope(wardrik.store, "workflows"),
         target: {Wardrik.Workflows.Triggered, wardrik}
       ] ++ Keyword.take(wardrik.triggers, [:reconcile])}

    children = [
      {Wardrik.Membership, watchers(wardrik)},
      {Task.Supervisor, name: tasks(wardrik)},
      servers,
      triggers,
      {Keeper, wardrik}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc "Returns the name of the `Wardrik.Triggers` that start workflows' runs."
  @spec triggers(Wardrik.t()) :: atom()
  def triggers(%Wardrik{name: name}), do: Module.concat([name, Workflows, Triggers])

  @doc """
  Starts a run of the workflow that `fields` hold, for the scope's principal.

  ## Options

    * `:owner` - who keeps the workflow, and so the run. `"deployment"` unless set.
    * `:inputs` - the run's inputs, by name. See `Wardrik.Workflow.read_inputs/2`.
    * `:event` - what started the run, read as `event`. `nil` unless set.
    * `:trigger` - the trigger of the workflow's `on` that started the run. `nil` unless set.

  Running a job on a runner is `runner.use` on `{:runner, name}`, for each runner the workflow
  names. Your authorizer decides it for the scope.
  """
  @spec start(Wardrik.Scope.t(), map(),
          owner: String.t(),
          inputs: map(),
          event: term(),
          trigger: String.t()
        ) ::
          {:ok, Run.t()} | {:error, Error.t()}
  def start(%Wardrik.Scope{} = scope, fields, opts \\ []) do
    wardrik = Instance.fetch!(scope.wardrik)

    with {:ok, workflow} <- refuse(Workflow.decode(fields)),
         {:ok, inputs} <- refuse(Workflow.read_inputs(workflow, Keyword.get(opts, :inputs, %{}))),
         :ok <- check_runners(wardrik, workflow),
         :ok <- authorize_runners(scope, workflow),
         id = new_id(),
         contexts = build_contexts(workflow, id, inputs, opts[:event]),
         {:ok, title} <- refuse(Workflow.write_title(workflow, contexts)),
         {:ok, group} <- name_group(workflow, contexts) do
      run =
        Run.new(id,
          title: title,
          workflow: workflow,
          source: fields,
          owner: Keyword.get(opts, :owner, Wardrik.Owned.deployment()),
          principal: scope.principal,
          inputs: inputs,
          event: opts[:event],
          trigger: opts[:trigger],
          group: group,
          at: DateTime.truncate(DateTime.utc_now(), :millisecond)
        )

      :ok = Records.put(wardrik, run)
      :ok = admit(wardrik, run)
      fetch(wardrik, run.id)
    end
  end

  defp build_contexts(workflow, id, inputs, event) do
    %{
      "inputs" => inputs,
      "event" => event,
      "run" => %{"id" => id, "name" => workflow.name}
    }
  end

  defp name_group(%Workflow{concurrency: nil}, _contexts), do: {:ok, nil}

  defp name_group(%Workflow{concurrency: concurrency}, contexts),
    do: refuse(Concurrency.name_group(concurrency, contexts))

  defp admit(wardrik, %Run{group: nil, id: id}), do: carry_on(wardrik, id)

  defp admit(wardrik, %Run{id: id} = run) do
    wardrik
    |> ensure_group(run)
    |> GenServer.call({:admit, id}, :infinity)
  end

  @doc false
  @spec settle(Wardrik.t(), Run.t()) :: :ok
  def settle(_wardrik, %Run{group: nil}), do: :ok

  def settle(wardrik, %Run{} = run) do
    wardrik
    |> ensure_group(run)
    |> GenServer.cast(:settle)
  end

  defp ensure_group(wardrik, %Run{owner: owner, group: group}) do
    key = ConcurrencyGroup.key(owner, group)
    child = {ConcurrencyGroup, key: key, initial_state: %{owner: owner, group: group}}

    {:ok, {pid, _meta}} =
      wardrik
      |> servers()
      |> WardrikCore.Servers.ensure_started_child(child)

    pid
  end

  @doc "Returns the run `id`."
  @spec fetch(atom() | Wardrik.t(), String.t()) :: {:ok, Run.t()} | {:error, Error.t()}
  def fetch(instance, id) do
    wardrik = Instance.fetch!(instance)

    case Records.get(wardrik, id) do
      %Run{} = run -> {:ok, run}
      nil -> {:error, Error.new(:not_found, "There's no workflow run #{id}.")}
    end
  end

  @doc "Returns every run, the newest first."
  @spec list(atom() | Wardrik.t()) :: [Run.t()]
  def list(instance) do
    instance
    |> Instance.fetch!()
    |> Records.list()
  end

  @doc "Cancels the run `id`. A run that has ended stays as it is."
  @spec cancel(atom() | Wardrik.t(), String.t()) :: {:ok, Run.t()} | {:error, Error.t()}
  def cancel(instance, id) do
    wardrik = Instance.fetch!(instance)

    with {:ok, run} <- fetch(wardrik, id),
         do: cancel_running(wardrik, run)
  end

  @doc """
  Runs an ended run again, from some of its jobs. The jobs run again with one more attempt, and so
  does every job after them. The rest keep how they ended and their outputs.

  A run that just ended may still be stopping. The rerun waits up to five seconds for it to stop,
  and then says to try again.

  ## Options

    * `:jobs` - the IDs of the jobs to run again. Every job that failed or was cancelled unless
      set.
  """
  @spec rerun(atom() | Wardrik.t(), String.t(), jobs: [String.t()]) ::
          {:ok, Run.t()} | {:error, Error.t()}
  def rerun(instance, id, opts \\ []) do
    wardrik = Instance.fetch!(instance)

    with {:ok, run} <- fetch(wardrik, id),
         :ok <- check_ended(run),
         {:ok, jobs} <- choose_jobs(run, opts[:jobs]),
         :ok <- await_stopped(wardrik, id) do
      again = wait_in_group(Run.rerun(run, jobs))
      :ok = Records.put(wardrik, again)
      :ok = admit(wardrik, again)
      fetch(wardrik, id)
    end
  end

  @doc """
  Subscribes the calling process to the run `id`. It receives `{Wardrik.Workflows.Engine, run}` each
  time the run changes, the last time when it ends.

  In a cluster, `subscribe/2` returns once every node lists the subscription, so the calling
  process receives each change that any node makes after `subscribe/2` returns.
  """
  @spec subscribe(atom() | Wardrik.t(), String.t()) :: :ok
  def subscribe(instance, id) do
    instance
    |> Instance.fetch!()
    |> watchers()
    |> Wardrik.Membership.join([{id, %{}}])
  end

  @doc false
  @spec notify(Wardrik.t(), Run.t()) :: :ok
  def notify(wardrik, %Run{id: id} = run) do
    wardrik
    |> watchers()
    |> Group.dispatch(id, {__MODULE__, run})
  end

  @doc false
  @spec carry_on(Wardrik.t(), String.t()) :: :ok
  def carry_on(wardrik, id) do
    child = {Server, key: id, initial_state: %{id: id}}

    {:ok, {_pid, _meta}} =
      wardrik
      |> servers()
      |> WardrikCore.Servers.ensure_started_child(child)

    :ok
  end

  @doc false
  @spec servers(Wardrik.t()) :: atom()
  def servers(wardrik), do: Module.concat(wardrik.name, Workflows.Runs)

  @doc false
  @spec tasks(Wardrik.t()) :: atom()
  def tasks(wardrik), do: Module.concat(wardrik.name, Workflows.Tasks)

  defp watchers(wardrik), do: Module.concat(wardrik.name, Workflows.Watchers)

  defp cancel_running(wardrik, %Run{status: :running, id: id} = run) do
    found =
      wardrik
      |> servers()
      |> DurableServer.Supervisor.lookup(id)

    case found do
      {server, _meta} -> GenServer.call(server, :cancel)
      nil -> {:ok, run}
    end
  end

  defp cancel_running(wardrik, %Run{status: :pending} = run) do
    cancelled = Run.cancel(run, DateTime.truncate(DateTime.utc_now(), :millisecond))
    :ok = Records.put(wardrik, cancelled)
    notify(wardrik, cancelled)
    :ok = settle(wardrik, cancelled)
    {:ok, cancelled}
  end

  defp cancel_running(_wardrik, run), do: {:ok, run}

  defp await_stopped(wardrik, id) do
    found =
      wardrik
      |> servers()
      |> DurableServer.Supervisor.lookup(id)

    case found do
      {pid, _meta} -> await_down(pid, id)
      nil -> :ok
    end
  end

  defp await_down(pid, id) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      @stopping ->
        Process.demonitor(ref, [:flush])
        {:error, Error.new(:conflict, "The workflow run #{id} is still stopping. Try again.")}
    end
  end

  defp wait_in_group(%Run{group: nil} = run), do: run
  defp wait_in_group(run), do: %{run | status: :pending}

  defp check_ended(%Run{status: status, id: id}) when status in [:running, :pending],
    do: {:error, Error.new(:conflict, "The workflow run #{id} is still running.")}

  defp check_ended(_run), do: :ok

  defp choose_jobs(run, nil) do
    case Run.find_failed(run) do
      [] ->
        {:error,
         Error.new(
           :invalid_request,
           "No job of the run #{run.id} failed. Name the jobs to run again."
         )}

      failed ->
        {:ok, failed}
    end
  end

  defp choose_jobs(run, jobs) do
    case jobs -- Map.keys(run.jobs) do
      [] ->
        {:ok, jobs}

      [job | _rest] ->
        {:error,
         Error.new(:invalid_request, "The workflow #{run.workflow.name} has no job #{job}.")}
    end
  end

  defp check_runners(wardrik, workflow) do
    case list_runners(workflow) -- Map.keys(wardrik.runners) do
      [] ->
        :ok

      [name | _rest] ->
        {:error, Error.new(:invalid_request, describe_runner(name, wardrik.runners))}
    end
  end

  defp authorize_runners(scope, workflow) do
    workflow
    |> list_runners()
    |> Enum.find_value(:ok, &refuse_runner(scope, &1))
  end

  defp refuse_runner(scope, name) do
    case Wardrik.Authorizer.authorize(scope, action: "runner.use", resource: {:runner, name}) do
      :ok ->
        nil

      {:error, :not_found} ->
        {:error, Error.new(:not_found, "There's no runner #{name}.")}

      {:error, :forbidden} ->
        {:error, Error.new(:forbidden, "You may not use the runner #{name}.")}
    end
  end

  defp list_runners(workflow) do
    workflow.jobs
    |> Enum.map(& &1.runs_on)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp describe_runner(name, runners) when map_size(runners) == 0,
    do: "There's no runner #{name}: no runners are set up."

  defp describe_runner(name, runners) do
    known =
      runners
      |> Map.keys()
      |> Enum.sort()
      |> Enum.join(", ")

    "There's no runner #{name}. The runners are #{known}."
  end

  defp refuse({:ok, value}), do: {:ok, value}
  defp refuse({:error, why}), do: {:error, Error.new(:invalid_request, why)}

  defp new_id do
    bytes = :crypto.strong_rand_bytes(12)
    "wfr_" <> Base.url_encode64(bytes, padding: false)
  end
end
