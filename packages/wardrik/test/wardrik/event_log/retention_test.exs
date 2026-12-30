defmodule Wardrik.EventLog.RetentionTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog
  import Wardrik.EventLog.Test.Events

  alias Wardrik.EventLog.Cursor
  alias Wardrik.EventLog.Log
  alias Wardrik.EventLog.Retention
  alias Wardrik.Test.CountingStore

  setup :start_events

  setup %{events: events} do
    emit_stop(events, "agt_1", ~U[2000-01-01 00:00:00Z])
    emit_stop(events, "agt_1", ~U[2000-01-02 00:00:00Z])
    emit_stop(events, "agt_1")
    :ok
  end

  defp drop(events, cursor) do
    {:ok, %{events: [%{"type" => "wardrik.events.dropped"} = dropped | _rest]}} =
      Wardrik.EventLog.page(events, ["agt_1"], after: Cursor.encode(cursor))

    dropped["data"]
  end

  test "drops the events written before the cutoff, and says so to a reader after them", %{
    events: events
  } do
    :ok = Wardrik.EventLog.trim(events, ~U[2000-01-03 00:00:00Z])

    assert sequences(events, ["agt_1"]) == ["wardrik.events.dropped", "000000000003"]
    assert drop(events, %{}) == %{"after" => 0, "oldest" => 3}
    assert drop(events, %{{"agt_1", nil} => 1}) == %{"after" => 1, "oldest" => 3}

    assert sequences(events, ["agt_1"], after: Cursor.encode(%{{"agt_1", nil} => 2})) ==
             ["000000000003"]
  end

  test "reads back newest first only as far as the oldest event kept", %{events: events} do
    :ok = Wardrik.EventLog.trim(events, ~U[2000-01-03 00:00:00Z])

    assert {:ok, %{events: [%{"sequence" => "000000000003"}], next: next}} =
             Wardrik.EventLog.page(events, ["agt_1"], order: :newest, limit: 5)

    assert {:ok, %{{"agt_1", nil} => 2}} = Cursor.decode(next)

    assert {:ok, %{events: []}} =
             Wardrik.EventLog.page(events, ["agt_1"], order: :newest, before: next)
  end

  test "drops what's already dropped once", %{events: events} do
    :ok = Wardrik.EventLog.trim(events, ~U[2000-01-02 00:00:00Z])
    :ok = Wardrik.EventLog.trim(events, ~U[2000-01-02 00:00:00Z])
    :ok = Wardrik.EventLog.trim(events, ~U[2000-01-03 00:00:00Z])

    assert drop(events, %{}) == %{"after" => 0, "oldest" => 3}
  end

  test "carries on numbering after every event is dropped and the events restart", %{
    events: events,
    store: store
  } do
    :ok = Wardrik.EventLog.trim(events, DateTime.add(DateTime.utc_now(), 1, :day))
    cursor = Wardrik.EventLog.head(events, ["agt_1"])
    assert {:ok, %{{"agt_1", nil} => 3}} = Cursor.decode(cursor)

    stop_supervised!(Wardrik.EventLog)
    start_supervised!({Wardrik.EventLog, name: events, store: store, deployment: "test"})
    trim_events(events)
    emit_stop(events, "agt_1")

    assert sequences(events, ["agt_1"]) == ["wardrik.events.dropped", "000000000004"]
  end

  test "trims as it starts and every hour after, keeping the days it's given", %{
    events: events
  } do
    {Retention, retention, :worker, _modules} =
      events
      |> Supervisor.which_children()
      |> List.keyfind(Retention, 0)

    send(retention, :trim)
    trim_events(events)

    assert sequences(events, ["agt_1"]) == ["wardrik.events.dropped", "000000000003"]
  end

  test "logs a trim it couldn't make", %{events: events} do
    expect(Wardrik.Store, :put, fn _store, _key, _value, _opts -> {:error, :down} end)

    assert capture_log(fn -> Wardrik.EventLog.trim(events, ~U[2000-01-03 00:00:00Z]) end) =~
             ~s(Couldn't trim {"agt_1", nil}'s events: :down)
  end

  test "keeps every event with infinite retention", %{store: store} do
    start_supervised!({Wardrik.EventLog, name: :infinite, store: store, retention: :infinity},
      id: :infinite
    )

    children = Supervisor.which_children(:infinite)
    refute List.keyfind(children, Retention, 0)
  end

  test "reads as many times for twenty logs with nothing to drop as for three", context do
    store_name = :"counting #{context.test}"
    store = CountingStore.new(store_name)
    events = :"counted #{context.test}"
    start_supervised!({Wardrik.Store, store}, id: :counting)
    start_supervised!({Wardrik.EventLog, name: events, store: store}, id: :counted)

    count = fn cutoff ->
      CountingStore.count_reads(fn -> Wardrik.EventLog.trim(events, cutoff) end)
    end

    for n <- 1..3, do: emit_stop(events, "agt_#{n}")
    few = count.(~U[2000-01-03 00:00:00Z])

    for n <- 4..20, do: emit_stop(events, "agt_#{n}")
    assert count.(~U[2000-01-03 00:00:00Z]) == few

    tomorrow = DateTime.add(DateTime.utc_now(), 1, :day)
    count.(tomorrow)
    assert sequences(events, ["agt_20"]) == ["wardrik.events.dropped"]
    assert count.(tomorrow) == few
  end

  test "lists only the logs with an expired event, past a number no event took", %{
    events: events,
    store: store
  } do
    emit_stop(events, "agt_2")
    kept = Wardrik.Store.scope(store, "wardrik_events")
    logs = [{"agt_1", nil}, {"agt_2", nil}]

    assert Log.list_expired(kept, logs, ~U[2000-01-03 00:00:00Z]) == [{"agt_1", nil}]

    :ok = Wardrik.Store.delete(kept, Log.key({"agt_1", nil}, 1))
    assert Log.list_expired(kept, logs, ~U[2000-01-03 00:00:00Z]) == [{"agt_1", nil}]
    assert Log.list_expired(kept, logs, ~U[2000-01-01 12:00:00Z]) == []
  end
end
