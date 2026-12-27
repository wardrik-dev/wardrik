defmodule Wardrik.Triggers.Scheduler do
  @moduledoc false

  use GenServer

  alias Wardrik.Triggers.Clock
  alias Wardrik.Triggers.Records
  alias Wardrik.Triggers.Run
  alias Wardrik.Triggers.Trigger

  require Logger

  @longest :timer.hours(24)

  @doc "Starts the scheduler."
  @spec start_link(map()) :: GenServer.on_start()
  def start_link(settings),
    do: GenServer.start_link(__MODULE__, settings, name: settings.scheduler)

  @impl GenServer
  def init(settings) do
    _monitor = :erlang.monitor(:time_offset, :clock_service)
    {:ok, %{settings: settings, timers: %{}}, {:continue, :reconcile}}
  end

  @impl GenServer
  def handle_continue(:reconcile, state) do
    tick(state.settings)
    {:noreply, reconcile(state)}
  end

  @impl GenServer
  def handle_call(:reconcile, _from, state), do: {:reply, :ok, reconcile(state)}

  def handle_call({:set, agent_id, trigger}, _from, state) do
    case set(state.settings, agent_id, trigger) do
      {:ok, record} ->
        {:reply, {:ok, trigger}, arm(state, {agent_id, trigger.name}, Records.next_at(record))}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:remove, agent_id, name}, _from, state) do
    case Records.lookup(state.settings.store, agent_id: agent_id, name: name) do
      nil ->
        {:reply, {:error, :not_found}, state}

      {_record, _vsn} ->
        case Records.delete(state.settings.store, agent_id: agent_id, name: name) do
          :ok -> {:reply, :ok, disarm(state, {agent_id, name})}
          error -> {:reply, error, state}
        end
    end
  end

  def handle_call({:pause, agent_id, name}, _from, state) do
    case pause(state.settings, [agent_id: agent_id, name: name], DateTime.utc_now()) do
      :ok -> {:reply, :ok, disarm(state, {agent_id, name})}
      reply -> {:reply, reply, state}
    end
  end

  def handle_call({:resume, agent_id, name}, _from, state) do
    case resume(state.settings, [agent_id: agent_id, name: name], DateTime.utc_now()) do
      {:ok, record} -> {:reply, :ok, arm(state, {agent_id, name}, Records.next_at(record))}
      reply -> {:reply, reply, state}
    end
  end

  @impl GenServer
  def handle_info(:reconcile, state) do
    tick(state.settings)
    {:noreply, reconcile(state)}
  end

  def handle_info({:CHANGE, _monitor, :time_offset, :clock_service, _offset}, state) do
    state =
      state.timers
      |> Map.keys()
      |> Enum.reduce(state, &disarm(&2, &1))
      |> reconcile()

    {:noreply, state}
  end

  def handle_info({:due, key, ref}, %{timers: timers} = state) do
    case Map.fetch(timers, key) do
      {:ok, {^ref, _timer, _next_at}} ->
        {:noreply, due(%{state | timers: Map.delete(timers, key)}, key)}

      _stale ->
        {:noreply, state}
    end
  end

  defp set(settings, agent_id, trigger) do
    now = DateTime.utc_now()

    case Records.lookup(settings.store, agent_id: agent_id, name: trigger.name) do
      nil ->
        record = %{
          "agent_id" => agent_id,
          "trigger" => Trigger.encode(trigger),
          "next_at" => upcoming(trigger, now),
          "last_at" => nil,
          "failures" => 0
        }

        with :ok <- Records.put(settings.store, record, nil), do: {:ok, record}

      {record, vsn} ->
        record = change(settings, record, trigger, now)
        with :ok <- Records.put(settings.store, record, vsn), do: {:ok, record}
    end
  end

  defp change(_settings, %{"paused" => %{}} = record, trigger, _now),
    do: %{record | "trigger" => Trigger.encode(trigger)}

  defp change(settings, record, trigger, now) do
    next_at =
      case Records.trigger(record, settings.sources) do
        {:ok, %Trigger{every: every, at: at, timezone: timezone}}
        when {every, at, timezone} == {trigger.every, trigger.at, trigger.timezone} ->
          record["next_at"]

        _changed_or_unread ->
          upcoming(trigger, now)
      end

    %{record | "trigger" => Trigger.encode(trigger), "next_at" => next_at}
  end

  defp pause(settings, key, now) do
    case Records.lookup(settings.store, key) do
      nil -> {:error, :not_found}
      {%{"paused" => %{}}, _vsn} -> :unchanged
      {_running, _vsn} -> put_paused(settings, key, now)
    end
  end

  defp put_paused(settings, key, now) do
    with {:ok, _record} <-
           Records.update(settings.store, key, &Records.pause(&1, now, :requested)),
         do: :ok
  end

  # Missed runs while paused are let go: the next run is the first after now.
  defp resume(settings, key, now) do
    case Records.lookup(settings.store, key) do
      nil -> {:error, :not_found}
      {%{"paused" => %{}} = record, vsn} -> put_resumed(settings, key, record, vsn, now)
      {_running, _vsn} -> :unchanged
    end
  end

  defp put_resumed(settings, key, record, vsn, now) do
    with {:ok, trigger} <- Records.trigger(record, settings.sources),
         resumed = Records.resume(record, upcoming(trigger, now)),
         :ok <- Records.put(settings.store, resumed, vsn) do
      {:ok, resumed}
    else
      {:error, :conflict} -> resume(settings, key, now)
      error -> error
    end
  end

  defp reconcile(%{settings: settings} = state) do
    settings.store
    |> Records.records()
    |> Enum.reduce(state, fn %{"agent_id" => agent_id, "trigger" => %{"name" => name}} = record,
                             state ->
      arm(state, {agent_id, name}, Records.next_at(record))
    end)
  end

  defp due(%{settings: settings} = state, {agent_id, name} = key) do
    case Records.lookup(settings.store, agent_id: agent_id, name: name) do
      nil -> state
      {record, vsn} -> claim(state, key, record, vsn, DateTime.utc_now())
    end
  end

  defp claim(state, key, record, vsn, now) do
    due = Records.next_at(record)

    if due == nil or DateTime.after?(due, now),
      do: arm(state, key, due),
      else: run(state, key, record, vsn, due, now)
  end

  defp run(%{settings: settings} = state, key, record, vsn, due, now) do
    case Records.trigger(record, settings.sources) do
      {:ok, trigger} ->
        claim_run(state, key, trigger, record, vsn, due, now)

      {:error, why} ->
        {agent_id, name} = key

        Logger.warning(
          "#{agent_id}'s trigger #{name} didn't run, because it doesn't read: #{why}"
        )

        Records.update(settings.store, [agent_id: agent_id, name: name], &clear_next/1)
        disarm(state, key)
    end
  end

  defp claim_run(
         %{settings: settings} = state,
         {agent_id, _name} = key,
         trigger,
         record,
         vsn,
         due,
         now
       ) do
    claimed = %{
      record
      | "next_at" => following(trigger, now),
        "last_at" => DateTime.to_iso8601(now)
    }

    case Records.put(settings.store, claimed, vsn) do
      :ok ->
        Task.Supervisor.start_child(settings.tasks, Run, :clock, [
          settings,
          [agent_id: agent_id, trigger: trigger, due: due, now: now]
        ])

        arm(state, key, Records.next_at(claimed))

      {:error, _taken} ->
        due(state, key)
    end
  end

  defp clear_next(record), do: Map.put(record, "next_at", nil)

  defp following(%Trigger{clock: {:at, _at}}, _now), do: nil
  defp following(trigger, now), do: upcoming(trigger, now)

  defp upcoming(%Trigger{clock: nil}, _now), do: nil

  defp upcoming(%Trigger{clock: clock, timezone: timezone, jitter: jitter}, now) do
    case Clock.next(clock, timezone, now) do
      nil ->
        nil

      next ->
        next
        |> DateTime.add(jitter(jitter))
        |> DateTime.to_iso8601()
    end
  end

  defp jitter(0), do: 0
  defp jitter(jitter), do: :rand.uniform(jitter + 1) - 1

  defp arm(state, key, nil), do: disarm(state, key)

  defp arm(state, key, next_at) do
    case Map.fetch(state.timers, key) do
      {:ok, {_ref, _timer, ^next_at}} ->
        state

      _other ->
        state
        |> disarm(key)
        |> start_timer(key, next_at)
    end
  end

  defp start_timer(state, key, next_at) do
    ref = make_ref()

    delay =
      next_at
      |> DateTime.diff(DateTime.utc_now(), :millisecond)
      |> max(0)
      |> min(@longest)

    timer = Process.send_after(self(), {:due, key, ref}, delay)
    %{state | timers: Map.put(state.timers, key, {ref, timer, next_at})}
  end

  defp disarm(state, key) do
    case Map.pop(state.timers, key) do
      {{_ref, timer, _next_at}, timers} ->
        _left = Process.cancel_timer(timer)
        %{state | timers: timers}

      {nil, _timers} ->
        state
    end
  end

  defp tick(%{reconcile: :infinity}), do: :ok
  defp tick(%{reconcile: ms}), do: Process.send_after(self(), :reconcile, ms)
end
