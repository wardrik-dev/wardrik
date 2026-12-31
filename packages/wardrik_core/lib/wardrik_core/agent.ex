defmodule WardrikCore.Agent do
  @moduledoc false
  use DurableServer, vsn: 2

  alias Wardrik.Resume
  alias WardrikCore.Agent.State
  alias WardrikCore.Agent.Stored
  alias WardrikCore.Event
  alias WardrikCore.Span
  alias WardrikCore.Turn

  require Logger

  # Timers wait at most a day, then check again, because send_after takes no more than ~49 days.
  @longest :timer.hours(24)
  @hour :timer.hours(1)
  @minute :timer.minutes(1)
  @first_configure 1_000
  @last_configure :timer.minutes(10)

  @impl DurableServer
  def dump_state(%State{} = state), do: State.dump(state)

  # Version 1 didn't keep when a turn parked. One parked then counts as parked as it loads, so it
  # waits a whole approval_timeout from the upgrade.
  @impl DurableServer
  def load_state(1, %{"parked" => %{} = parked} = state) do
    at = DateTime.to_iso8601(DateTime.utc_now())
    load_state(2, %{state | "parked" => Map.put(parked, "at", at)})
  end

  def load_state(_vsn, state), do: State.load(state)

  @impl DurableServer
  def init(%State{} = state, info) do
    Logger.info("Initializing agent #{state.agent_id}")

    Process.flag(:trap_exit, true)
    _monitor = :erlang.monitor(:time_offset, :clock_service)
    state = %{state | configure: info[:configure]}

    # DurableServer's init can't return a continue, so configure and drain the queue by message.
    # credo:disable-for-next-line WardrikCore.Credo.Check.NoSelfSend
    if state.context == nil, do: send(self(), {:configure, @first_configure})
    # credo:disable-for-next-line WardrikCore.Credo.Check.NoSelfSend
    send(self(), :maybe_run)

    if state.context, do: start(state)
    {:ok, state, permanent: true}
  end

  @impl true
  def handle_call({:ask, text, metadata}, _from, %State{} = state) do
    if metadata[:id] in state.asked,
      do: {:reply, {:error, :already_asked}, state},
      else: queue(state, text, metadata)
  end

  # A saved state that can't be read is kept as it was, and the agent stops until it's fixed.
  def handle_call({:configure, opts}, _from, state) do
    state = configure(state, opts)

    case State.unreadable(state) do
      nil -> {:reply, :ok, state, {:continue, :maybe_run}, sync: true}
      reason -> {:stop, :permanent, {:error, {:unreadable, reason}}, state}
    end
  end

  def handle_call(:history, _from, state), do: {:reply, state.messages, state}

  def handle_call(:context, _from, state),
    do: {:reply, %{state.context | model: state.model, messages: state.messages}, state}

  def handle_call(:status, _from, state), do: {:reply, state.state, state}
  def handle_call(:expires_at, _from, state), do: {:reply, State.expires_at(state), state}
  def handle_call(:stop, _from, state), do: {:stop, :permanent, :ok, state}

  def handle_call({:resume, input, metadata}, _from, %State{state: :waiting} = state) do
    resume = build_resume(state, input, metadata)
    {:reply, :ok, State.reopen_turn(state), {:continue, {:resume, resume}}, sync: true}
  end

  def handle_call({:resume, input, metadata}, _from, %State{state: :running} = state) do
    if answerable?(state, input),
      do: {:reply, :ok, State.answer_later(state, input, metadata)},
      else: {:reply, {:error, :not_parked}, state}
  end

  def handle_call({:resume, _input, _metadata}, _from, state),
    do: {:reply, {:error, :not_parked}, state}

  def handle_call(:parked, _from, state), do: {:reply, State.waiting(state), state}

  def handle_call({:checkpoint, checkpoint}, {pid, _tag}, %State{task: %Task{pid: pid}} = state) do
    emit(state, [:turn, :checkpoint], %{calls: length(checkpoint.calls)}, %{})
    {:reply, :ok, State.put_checkpoint(state, checkpoint), sync: true}
  end

  def handle_call({:checkpoint, _checkpoint}, _from, state), do: {:reply, :stale, state}

  def handle_call(
        {:call_finished, call_id, outcome, measured},
        {pid, _tag},
        %State{task: %Task{pid: pid}} = state
      ),
      do: {:reply, :ok, State.put_result(state, call_id, outcome, measured), sync: true}

  def handle_call({:call_finished, _call_id, _outcome, _measured}, _from, state),
    do: {:reply, :stale, state}

  def handle_call({:call_resumed, call_id, recovery}, {pid, _tag}, state) do
    if state.calls[call_id] == pid,
      do: {:reply, :ok, State.note_running(state, call_id, recovery), sync: true},
      else: {:reply, :stale, state}
  end

  def handle_call(:interrupt, _from, %State{state: :running} = state),
    do: {:reply, :ok, stop_running(state, :interrupted), {:continue, :maybe_run}, sync: true}

  def handle_call(:interrupt, _from, %State{state: :waiting} = state) do
    stop_turn(state, %{outcome: :interrupted, kept: length(state.in_flight), dropped: 0})
    {:reply, :ok, State.drop_turn(state), {:continue, :maybe_run}, sync: true}
  end

  def handle_call(:interrupt, _from, state), do: {:reply, {:error, :idle}, state}

  def handle_call({:kill, call_id}, _from, %State{calls: calls} = state) do
    case Map.fetch(calls, call_id) do
      {:ok, pid} -> {:reply, kill_call(pid), state}
      :error -> {:reply, {:error, :not_running}, state}
    end
  end

  @impl true
  def handle_cast(request, state) do
    Logger.warning("Agent #{state.agent_id} ignored an unknown cast: #{inspect(request)}")
    {:noreply, state}
  end

  @impl true
  def handle_continue(:maybe_run, state) do
    if State.ready?(state), do: maybe_run(state), else: {:noreply, state}
  end

  def handle_continue({:resume, resume}, state), do: {:noreply, resume(state, resume)}

  defp maybe_run(%State{state: :due, checkpoint: checkpoint} = state) do
    messages = State.join_messages(state, checkpoint)
    context = turn_context(state, messages, checkpoint.span)
    {:noreply, start_turn(state, :recover, context, fn -> Turn.recover(context, checkpoint) end)}
  end

  defp maybe_run(%State{state: :idle, pending_messages: [_ | _]} = state) do
    {batch, state} = State.take_batch(state)
    context = turn_context(state, state.messages ++ batch, Span.root())

    started = %{
      message_ids: for(%{metadata: %{id: id}} <- batch, do: id),
      triggers: for(%{metadata: %{trigger: trigger}} <- batch, uniq: true, do: trigger)
    }

    checkpoint = Turn.checkpoint(context, [], context.max_rounds)

    state =
      state
      |> start_turn(:run, context, started, fn -> Turn.run(context) end)
      |> State.put_checkpoint(checkpoint)

    {:noreply, state}
  end

  defp maybe_run(%State{state: :waiting, answers: [{input, metadata} | rest]} = state) do
    state = %{state | answers: rest}

    if answerable?(state, input) do
      resume = build_resume(state, input, metadata)
      {:noreply, State.reopen_turn(state), {:continue, {:resume, resume}}, sync: true}
    else
      {:noreply, state, {:continue, :maybe_run}}
    end
  end

  defp maybe_run(%State{state: :running} = state), do: {:noreply, state}
  defp maybe_run(%State{state: :idle} = state), do: {:noreply, arm_idle(state), :hibernate}
  defp maybe_run(state), do: {:noreply, state, :hibernate}

  @impl true
  def handle_info(:maybe_run, state), do: {:noreply, state, {:continue, :maybe_run}}

  # A start or `configure/2` may have given it its settings first.
  def handle_info({:configure, wait}, %State{configure: {module, opts}, context: nil} = state) do
    # One that can't read its state waits; the next start or configure is told why.
    case settings(state, module, opts) do
      {:ok, settings} ->
        {:noreply, configure(state, WardrikCore.settings!(settings)), {:continue, :maybe_run}}

      :none ->
        Process.send_after(self(), {:configure, min(wait * 2, @last_configure)}, wait)
        {:noreply, state}
    end
  end

  def handle_info({:configure, _wait}, state), do: {:noreply, state}

  def handle_info({ref, result}, %State{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, result), {:continue, :maybe_run}, sync: true}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %State{task: %Task{ref: ref}} = state) do
    Logger.error("Turn crashed for agent #{state.agent_id}: #{inspect(reason)}")
    stop_turn(state, %{outcome: :crash})
    {:noreply, State.drop_turn(state), {:continue, :maybe_run}, sync: true}
  end

  def handle_info({ref, result}, %State{sleeping: {%Task{ref: ref}, seen}} = state) do
    Process.demonitor(ref, [:flush])
    report_sleep(state, result)
    sleep(%{state | sleeping: nil}, seen)
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, reason},
        %State{sleeping: {%Task{ref: ref}, seen}} = state
      ) do
    report_sleep(state, {:error, reason})
    sleep(%{state | sleeping: nil}, seen)
  end

  def handle_info({:timeout, timer, :idle_timeout}, state),
    do: {:noreply, handle_idle(state, timer)}

  def handle_info({:turn_timeout, ref}, %State{task: %Task{ref: ref}} = state),
    do: {:noreply, stop_running(state, :timeout), {:continue, :maybe_run}, sync: true}

  def handle_info({:turn_timeout, _ref}, state), do: {:noreply, state}

  def handle_info({:timeout, timer, :approval_timeout}, %State{expiry: timer} = state) do
    state = %{state | expiry: nil}
    expires_at = State.expires_at(state)

    if expired?(expires_at) do
      resume = reject_expired(state)
      {:noreply, State.reopen_turn(state), {:continue, {:resume, resume}}, sync: true}
    else
      {:noreply, arm_expiry(state)}
    end
  end

  def handle_info({:timeout, _timer, :approval_timeout}, state), do: {:noreply, state}

  def handle_info({:CHANGE, _monitor, :time_offset, :clock_service, _offset}, state),
    do: {:noreply, arm_expiry(state)}

  def handle_info({:call_started, call_id, pid}, %State{state: :running} = state),
    do: {:noreply, %{state | calls: Map.put(state.calls, call_id, pid)}}

  def handle_info({:call_started, _call_id, _pid}, state), do: {:noreply, state}

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state, {:continue, :maybe_run}}

  def handle_info(message, state) do
    Logger.debug("Unhandled message: #{inspect(message)}")
    {:noreply, state}
  end

  @impl true
  def terminate(reason, state) do
    if state.task, do: Task.shutdown(state.task, :brutal_kill)
    with {task, _seen} <- state.sleeping, do: Task.shutdown(task, :brutal_kill)
    park_again(state)
    emit(state, [:agent, :stop], %{}, %{reason: reason})
  end

  defp park_again(%State{state: :running, parked: %{}} = state) do
    case State.find_reason(state) do
      nil -> :ok
      reason -> stop_turn(state, %{outcome: :park, reason: reason})
    end
  end

  defp park_again(_state), do: :ok

  # Your code gives the settings; if it fails, the agent waits for them rather than restarting
  # over and over.
  defp settings(state, module, opts) do
    module.configure({state.agent_id, state.conversation}, opts)
  catch
    :error, reason ->
      error = Exception.normalize(:error, reason, __STACKTRACE__)
      Logger.error("Agent #{state.agent_id} got no settings: #{Exception.message(error)}")
      :none
  end

  # A loaded agent starts once it's configured, because only then are its events known.
  defp configure(%State{context: nil} = state, settings) do
    state = State.configure(state, settings)
    if State.ready?(state), do: start(state)
    arm_expiry(state)
  end

  defp configure(state, settings) do
    state
    |> State.configure(settings)
    |> arm_expiry()
  end

  defp start(state),
    do: emit(state, [:agent, :start], %{system_time: System.system_time()}, %{state: state.state})

  defp build_resume(state, input, metadata),
    do: %Resume{reason: state.parked.reason, input: input, metadata: metadata}

  defp resume(%State{parked: parked} = state, %Resume{} = resume) do
    messages = State.join_messages(state, parked)

    context = %{
      turn_context(state, messages, parked.span)
      | metadata: Map.merge(state.context.metadata, parked.metadata),
        measurements: parked.measurements
    }

    state
    |> start_turn(:resume, context, %{metadata: resume.metadata}, fn ->
      Turn.resume(context, resume)
    end)
    |> State.note_answered(resume.input)
  end

  defp arm_expiry(state) do
    expires_at = State.expires_at(state)

    state
    |> cancel_expiry()
    |> arm_expiry(expires_at)
  end

  defp arm_expiry(state, nil), do: state

  defp arm_expiry(state, expires_at) do
    delay =
      expires_at
      |> DateTime.diff(DateTime.utc_now(), :millisecond)
      |> max(0)
      |> min(@longest)

    %{state | expiry: :erlang.start_timer(delay, self(), :approval_timeout)}
  end

  defp cancel_expiry(%State{expiry: nil} = state), do: state

  defp cancel_expiry(%State{expiry: timer} = state) do
    _left = :erlang.cancel_timer(timer)
    %{state | expiry: nil}
  end

  defp expired?(nil), do: false
  defp expired?(expires_at), do: not DateTime.after?(expires_at, DateTime.utc_now())

  # Nothing is ever approved by waiting: each call still waiting is rejected, and the turn goes on.
  defp reject_expired(%State{context: %{approval_timeout: ms}} = state) do
    wait = describe_wait(ms)
    Logger.info("Agent #{state.agent_id} stopped waiting on a person after #{wait}")
    input = State.reject_waiting(state, "Nobody answered within #{wait}, so it wasn't done.")
    build_resume(state, input, %{expired: true})
  end

  defp describe_wait(ms) when rem(ms, @hour) == 0,
    do: count(div(ms, @hour), "hour")

  defp describe_wait(ms) when rem(ms, @minute) == 0,
    do: count(div(ms, @minute), "minute")

  defp describe_wait(ms), do: count(div(ms, 1000), "second")

  defp count(1, unit), do: "1 #{unit}"
  defp count(n, unit), do: "#{n} #{unit}s"

  defp answerable?(state, input) when is_map(input) and map_size(input) > 0 do
    case State.waiting(state) do
      {:tool_calls, waiting} ->
        ids = for {call, _outcome} <- waiting, do: call.id

        input
        |> Map.keys()
        |> Enum.all?(&(&1 in ids))

      _other ->
        false
    end
  end

  defp answerable?(_state, _input), do: false

  defp turn_context(state, messages, span) do
    agent = self()

    %{
      state.context
      | model: state.model,
        messages: messages,
        span: span,
        checkpoint: fn checkpoint ->
          GenServer.call(agent, {:checkpoint, checkpoint}, :timer.seconds(30))
        end,
        on_call: &report_call(agent, &1)
    }
  end

  defp report_call(agent, {:started, call_id, pid}) do
    send(agent, {:call_started, call_id, pid})
    :ok
  end

  defp report_call(agent, {:resumed, call_id, recovery}),
    do: :ok = GenServer.call(agent, {:call_resumed, call_id, recovery}, :timer.seconds(30))

  defp report_call(agent, {:finished, call_id, outcome, measured}),
    do: GenServer.call(agent, {:call_finished, call_id, outcome, measured}, :timer.seconds(30))

  defp start_turn(state, kind, context, started \\ %{}, fun) do
    started = Map.merge(started, %{span: context.span, kind: kind})
    emit(state, [:turn, :start], %{system_time: System.system_time()}, started)

    task = Task.async(fun)
    arm_timeout(state.context.timeout, task)

    state
    |> cancel_idle()
    |> State.running(task, kind, context.span)
  end

  defp arm_idle(%State{idle_timer: nil, sleeping: nil} = state),
    do: start_idle(state, state.idle_timeout)

  defp arm_idle(state), do: state

  defp start_idle(state, :infinity), do: state

  defp start_idle(state, ms),
    do: %{state | idle_timer: :erlang.start_timer(ms, self(), :idle_timeout)}

  defp cancel_idle(%State{idle_timer: nil} = state), do: state

  defp cancel_idle(%State{idle_timer: timer} = state) do
    _left = :erlang.cancel_timer(timer)
    %{state | idle_timer: nil}
  end

  defp handle_idle(%State{idle_timer: timer, state: :idle, pending_messages: []} = state, timer) do
    {module, opts} = state.sleep
    key = {state.agent_id, state.conversation}
    task = Task.async(fn -> module.prepare(key, opts) end)
    %{state | idle_timer: nil, sleeping: {task, length(state.messages)}}
  end

  defp handle_idle(%State{idle_timer: timer} = state, timer), do: %{state | idle_timer: nil}
  defp handle_idle(state, _stale), do: state

  defp report_sleep(_state, :ok), do: :ok

  defp report_sleep(state, {:error, reason}),
    do:
      Logger.warning(
        "Agent #{state.agent_id} went to sleep, but getting ready to sleep failed: #{inspect(reason)}"
      )

  defp sleep(%State{state: :idle, pending_messages: [], messages: messages} = state, seen)
       when length(messages) == seen,
       do: {:stop, :permanent, state}

  defp sleep(state, _seen), do: {:noreply, state, {:continue, :maybe_run}}

  defp kill_call(pid) do
    if Process.alive?(pid) do
      Process.exit(pid, :kill)
      :ok
    else
      {:error, :not_running}
    end
  end

  defp arm_timeout(:infinity, _task), do: :ok
  defp arm_timeout(ms, task), do: Process.send_after(self(), {:turn_timeout, task.ref}, ms)

  defp stop_running(state, outcome) do
    case Task.shutdown(state.task, :brutal_kill) do
      {:ok, result} ->
        finish(state, result)

      _stopped ->
        stop_turn(state, %{outcome: outcome, kept: length(state.in_flight), dropped: 0})
        State.drop_turn(state)
    end
  end

  defp finish(state, result) do
    result = keepable(state, result)
    stop_turn(state, handle_finish(result))
    log_ended(state, result)

    state
    |> State.finish_turn(result)
    |> arm_expiry()
  end

  # A turn waiting on what the agent can't save fails, rather than every save after it.
  defp keepable(state, {:park, reason, _context} = result) do
    case Stored.unkept(reason, state.context) do
      nil -> result
      why -> {:error, "The turn can't wait: #{why}."}
    end
  end

  defp keepable(_state, result), do: result

  defp handle_finish({:park, reason, _context}), do: %{outcome: :park, reason: reason}
  defp handle_finish({:ok, context}), do: %{outcome: :ok, messages: answer(context.messages)}
  defp handle_finish({:error, reason}), do: %{outcome: :error, reason: reason}
  defp handle_finish(result), do: %{outcome: elem(result, 0)}

  defp answer(messages) do
    messages
    |> Enum.reverse()
    |> Enum.take_while(fn message -> message.role != :user end)
    |> Enum.reverse()
  end

  defp queue(state, text, metadata) do
    if state.state == :running, do: Turn.yield(state.task.pid)

    metadata =
      metadata
      |> Map.put_new_lazy(:id, &message_id/0)
      |> Map.put_new_lazy(:sent_at, fn -> DateTime.truncate(DateTime.utc_now(), :second) end)

    message = ReqLLM.Context.user(text, metadata)
    state = State.queue(state, message)

    emit(state, [:message, :queued], %{queued: length(state.pending_messages)}, %{
      message: message
    })

    {:reply, :ok, state, {:continue, :maybe_run}, sync: true}
  end

  defp message_id do
    random = :crypto.strong_rand_bytes(12)
    "msg_" <> Base.url_encode64(random, padding: false)
  end

  defp log_ended(state, {:park, reason, _context}),
    do: Logger.info("Turn parked for agent #{state.agent_id}: #{inspect(reason)}")

  defp log_ended(state, {:error, reason}),
    do: Logger.error("Turn failed for agent #{state.agent_id}: #{inspect(reason)}")

  defp log_ended(_state, {:ok, _context}), do: :ok

  defp stop_turn(state, ended) do
    measured = %{duration: System.monotonic_time() - state.started_at}

    emit(
      state,
      [:turn, :stop],
      measured,
      Map.merge(%{span: state.span, kind: state.turn_kind}, ended)
    )
  end

  defp emit(state, event, measurements, metadata) do
    metadata = Map.merge(metadata, %{agent_id: state.agent_id, conversation: state.conversation})
    Event.emit(state.context, [:wardrik_core | event], measurements, metadata)
  end
end
