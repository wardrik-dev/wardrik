defmodule Wardrik.EventLog.TailTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog
  import Wardrik.EventLog.Test.Events

  alias Wardrik.EventLog.Cursor

  setup :start_events

  defp sequence({event, _cursor}), do: event["sequence"] || event["type"]

  defp following(stream, events, sequence) do
    Stream.each(stream, fn
      {%{"sequence" => ^sequence}, _cursor} -> emit_stop(events, "agt_1")
      _other -> :ok
    end)
  end

  defp write(store, sequence) do
    number =
      sequence
      |> Integer.to_string()
      |> String.pad_leading(12, "0")

    now = DateTime.to_iso8601(DateTime.utc_now())
    event = %{"type" => "wardrik.agent.stopped", "sequence" => number, "time" => now}
    {:ok, _vsn} = Wardrik.Store.put(store, "events/agt_1/" <> number, event)
    send(self(), {Wardrik.EventLog, {"agt_1", nil}, event})
  end

  defp emit_unkept(events) do
    stub(Wardrik.Store, :put, fn _store, _key, _value, _opts -> {:error, :down} end)

    assert capture_log(fn -> emit_stop(events, "agt_1") end) =~
             "Couldn't keep wardrik.agent.stopped"
  end

  describe "subscribing" do
    test "sends each event to the processes whose resources cover its log", %{events: events} do
      :ok = Wardrik.EventLog.subscribe(events, ["agt_1", {"agt_2", "C1"}])

      for log <- ["agt_1", {"agt_1", "C1"}, "agt_10", "agt_2", {"agt_2", "C1"}, {"agt_2", "C2"}],
          do: emit_stop(events, log)

      assert_received {Wardrik.EventLog, {"agt_1", nil}, _event}
      assert_received {Wardrik.EventLog, {"agt_1", "C1"}, _event}
      assert_received {Wardrik.EventLog, {"agt_2", "C1"}, _event}
      refute_received {Wardrik.EventLog, {"agt_1", nil}, _event}
      refute_received {Wardrik.EventLog, _log, _event}
    end

    test "sends a conversation's subscriber none of the agent's other logs", %{events: events} do
      :ok = Wardrik.EventLog.subscribe(events, [{"agt_1", "C1"}])
      for log <- ["agt_1", {"agt_1", "C2"}, {"agt_1", "C1"}], do: emit_stop(events, log)

      assert_received {Wardrik.EventLog, {"agt_1", "C1"}, _event}
      refute_received {Wardrik.EventLog, _log, _event}
    end

    test "sends every log to a subscriber to :all", %{events: events} do
      :ok = Wardrik.EventLog.subscribe(events, :all)
      for log <- ["agt_1", {"agt_2", "C1"}], do: emit_stop(events, log)

      assert_received {Wardrik.EventLog, {"agt_1", nil}, _event}
      assert_received {Wardrik.EventLog, {"agt_2", "C1"}, _event}

      :ok = Wardrik.EventLog.unsubscribe(events, :all)
      emit_stop(events, "agt_1")

      refute_received {Wardrik.EventLog, _log, _event}
    end

    test "stops sending once unsubscribed", %{events: events} do
      :ok = Wardrik.EventLog.subscribe(events, ["agt_1", {"agt_1", nil}, {"agt_1", "C1"}])
      :ok = Wardrik.EventLog.unsubscribe(events, ["agt_1"])
      emit_stop(events, {"agt_1", "C2"})
      emit_stop(events, {"agt_1", "C1"})

      refute_received {Wardrik.EventLog, {"agt_1", "C2"}, _event}
      assert_received {Wardrik.EventLog, {"agt_1", "C1"}, _event}

      :ok = Wardrik.EventLog.unsubscribe(events, [{"agt_1", nil}, {"agt_1", "C1"}])
      emit_stop(events, {"agt_1", "C1"})

      refute_received {Wardrik.EventLog, _log, _event}
    end
  end

  describe "streaming on a node whose copy of the log lags behind" do
    setup context do
      name = :"lagging #{context.test}"
      store = Wardrik.Test.LaggingStore.new(name)
      events = :"lagging events #{context.test}"
      start_supervised!({Wardrik.Store, store}, id: :lagging_store)

      start_supervised!(
        {Wardrik.EventLog,
         name: events, store: store, deployment: "test", retries: [attempts: 3, max_wait: 0]},
        id: :lagging_events
      )

      trim_events(events)
      %{events: events, store: Wardrik.Store.scope(store, "wardrik_events")}
    end

    @tag timeout: 5_000
    test "passes on what was sent before the stream subscribed", %{events: events} do
      for _event <- 1..3, do: emit_stop(events, "agt_1")

      {:ok, stream} =
        Wardrik.EventLog.stream(events, [{"agt_1", nil}], after: Cursor.encode(%{}))

      taken = Enum.take(stream, 3)
      assert Enum.map(taken, &sequence/1) == ["000000000001", "000000000002", "000000000003"]
    end

    @tag timeout: 5_000
    test "passes on an event that arrives before the copy holds it", %{
      events: events,
      store: store
    } do
      for sequence <- 1..2, do: write(store, sequence)
      assert_received {Wardrik.EventLog, _log, %{"sequence" => "000000000001"}}

      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"], after: Cursor.encode(%{}))
      taken = Enum.take(stream, 2)
      assert Enum.map(taken, &sequence/1) == ["000000000001", "000000000002"]
    end
  end

  describe "streaming" do
    test "reads on from a cursor, then follows what's written", %{events: events} do
      emit_stop(events, "agt_1")
      emit_stop(events, "agt_1")
      cursor = Cursor.encode(%{{"agt_1", nil} => 1})

      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"], after: cursor)

      taken =
        stream
        |> following(events, "000000000002")
        |> Enum.take(2)

      assert Enum.map(taken, &sequence/1) == ["000000000002", "000000000003"]
      assert {_event, %{{"agt_1", nil} => 3}} = List.last(taken)
      refute_received {Wardrik.EventLog, _log, _event}
    end

    test "starts at what's written next without a cursor", %{events: events} do
      emit_stop(events, "agt_1")
      send(self(), {Wardrik.EventLog, {"agt_1", nil}, %{"type" => "wardrik.message.delta"}})

      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"])

      taken =
        stream
        |> Stream.each(fn {event, _cursor} ->
          if event["type"] == "wardrik.message.delta", do: emit_stop(events, {"agt_1", "C1"})
        end)
        |> Enum.take(2)

      assert Enum.map(taken, &sequence/1) == ["wardrik.message.delta", "000000000001"]

      assert [{_delta, head}, {%{"conversation" => "C1"}, _cursor}] =
               taken

      assert %{{"agt_1", nil} => 1} = head
    end

    test "follows one conversation's log, and none of the agent's others", %{events: events} do
      for log <- ["agt_1", {"agt_1", "C2"}, {"agt_1", "C1"}], do: emit_stop(events, log)

      {:ok, stream} =
        Wardrik.EventLog.stream(events, [{"agt_1", "C1"}], after: Cursor.encode(%{}))

      taken =
        stream
        |> Stream.each(fn _taken ->
          emit_stop(events, {"agt_1", "C2"})
          emit_stop(events, {"agt_1", "C1"})
        end)
        |> Enum.take(2)

      assert [{first, _cursor}, {second, cursor}] = taken
      assert %{"conversation" => "C1", "sequence" => "000000000001"} = first
      assert %{"conversation" => "C1", "sequence" => "000000000002"} = second
      assert cursor == %{{"agt_1", "C1"} => 2}
    end

    test "takes each kept event once", %{events: events} do
      emit_stop(events, "agt_1")
      {:ok, %{events: [first]}} = Wardrik.EventLog.page(events, ["agt_1"])
      send(self(), {Wardrik.EventLog, {"agt_1", nil}, first})

      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"], after: Cursor.encode(%{}))

      taken =
        stream
        |> following(events, "000000000001")
        |> Enum.take(2)

      assert Enum.map(taken, &sequence/1) == ["000000000001", "000000000002"]
    end

    test "waits for an event written ahead of one still being written", %{
      events: events,
      store: store
    } do
      store = Wardrik.Store.scope(store, "wardrik_events")
      write(store, 2)
      send(self(), {Wardrik.EventLog, {"agt_1", nil}, %{"type" => "wardrik.message.delta"}})

      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"], after: Cursor.encode(%{}))

      taken =
        stream
        |> Stream.each(fn {event, _cursor} ->
          if event["type"] == "wardrik.message.delta", do: write(store, 1)
        end)
        |> Enum.take(3)

      assert Enum.map(taken, &sequence/1) ==
               ["wardrik.message.delta", "000000000001", "000000000002"]
    end

    test "passes on an event the store couldn't keep, without a sequence", %{events: events} do
      send(self(), {Wardrik.EventLog, {"agt_1", nil}, %{"type" => "wardrik.message.delta"}})
      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"])

      taken =
        stream
        |> Stream.each(fn {event, _cursor} ->
          if event["type"] == "wardrik.message.delta", do: emit_unkept(events)
        end)
        |> Enum.take(2)

      assert [{_delta, _cursor}, {%{"type" => "wardrik.agent.stopped"} = stopped, _same}] = taken
      refute Map.has_key?(stopped, "sequence")
    end

    test "takes only the types asked for, and every gap", %{events: events} do
      emit_stop(events, "agt_1", ~U[2000-01-01 00:00:00Z])
      emit_stop(events, "agt_1")
      :ok = Wardrik.EventLog.trim(events, ~U[2001-01-01 00:00:00Z])
      send(self(), {Wardrik.EventLog, {"agt_1", nil}, %{"type" => "wardrik.message.delta"}})

      {:ok, stream} =
        Wardrik.EventLog.stream(events, ["agt_1"],
          after: Cursor.encode(%{}),
          types: ["wardrik.message.delta"]
        )

      taken = Enum.take(stream, 2)

      assert Enum.map(taken, &sequence/1) ==
               ["wardrik.events.dropped", "wardrik.message.delta"]
    end

    test "refuses a cursor it didn't write", %{events: events} do
      assert {:error, :invalid_cursor} = Wardrik.EventLog.stream(events, ["agt_1"], after: "nope")
    end

    test "closes after the events it follows have stopped", %{events: events} do
      emit_stop(events, "agt_1")
      {:ok, stream} = Wardrik.EventLog.stream(events, ["agt_1"], after: Cursor.encode(%{}))

      taken =
        stream
        |> Stream.each(fn _taken -> stop_supervised!(Wardrik.EventLog) end)
        |> Enum.take(1)

      assert [{%{"sequence" => "000000000001"}, _cursor}] = taken
    end
  end
end
