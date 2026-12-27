defmodule Wardrik.EventLogTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  import Wardrik.EventLog.Test.Events
  import Wardrik.EventLog.Test.Protocol

  alias Wardrik.EventLog.Cursor
  alias Wardrik.EventLog.Log

  setup :start_events

  defp count_lookups(fun) do
    test = self()

    stub(Wardrik.Store, :lookup, fn store, key ->
      send(test, :lookup)
      call_original(Wardrik.Store, :lookup, [store, key])
    end)

    fun.()
    count_received(:lookup, 0)
  end

  defp count_received(message, count) do
    receive do
      ^message -> count_received(message, count + 1)
    after
      0 -> count
    end
  end

  defp failing_once do
    stub(Wardrik.Store, :put, fn store, key, value, opts ->
      call_original(Wardrik.Store, :put, [store, key, value, opts])
    end)

    expect(Wardrik.Store, :put, fn _store, _key, _value, _opts -> {:error, :down} end)
  end

  defp failing(fun) do
    stub(Wardrik.Store, :put, fn _store, _key, _value, _opts -> {:error, :down} end)
    fun.()
    stub(Wardrik.Store, :put, &call_original(Wardrik.Store, :put, [&1, &2, &3, &4]))
  end

  test "keeps each agent's events in order, numbered from 1 with no gaps", %{events: events} do
    for _n <- 1..3, do: emit_stop(events, "agt_1")

    assert sequences(events, ["agt_1"]) == ["000000000001", "000000000002", "000000000003"]
  end

  test "numbers each conversation's log apart from the agent's", %{events: events} do
    emit_stop(events, "agt_1")
    emit_stop(events, {"agt_1", "C1"})
    emit_stop(events, {"agt_1", "C1"})

    assert sequences(events, [{"agt_1", nil}]) == ["000000000001"]
    assert sequences(events, [{"agt_1", "C1"}]) == ["000000000001", "000000000002"]
  end

  test "carries on numbering after a restart", %{events: events, store: store} do
    emit_stop(events, "agt_1")
    emit_stop(events, "agt_1")

    stop_supervised!(Wardrik.EventLog)
    start_supervised!({Wardrik.EventLog, name: events, store: store, deployment: "test"})
    emit_stop(events, "agt_1")

    last =
      events
      |> sequences(["agt_1"])
      |> List.last()

    assert last == "000000000003"
  end

  test "rebuilds activity from the log after a restart", %{events: events, store: store} do
    interrupted = %{"interrupts" => [%{"id" => "call_1"}]}
    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})

    :ok =
      Wardrik.EventLog.append(events, "agt_1", {"run.interrupted", "agents/agt_1", interrupted})

    parked = Wardrik.EventLog.activity(events, "agt_1")

    stop_supervised!(Wardrik.EventLog)
    start_supervised!({Wardrik.EventLog, name: events, store: store, deployment: "test"})

    assert Wardrik.EventLog.activity(events, "agt_1") == parked
    assert %{"pending" => 1, "doing" => [%{"interrupts" => [%{"id" => "call_1"}]}]} = parked

    stop_supervised!(Wardrik.EventLog)
    start_supervised!({Wardrik.EventLog, name: events, store: store, deployment: "test"})
    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})

    assert %{"pending" => 2, "doing" => [%{"type" => "wardrik.run.interrupted"}]} =
             Wardrik.EventLog.activity(events, "agt_1")
  end

  test "deletes one conversation's log, and leaves the agent's own and its other conversations'",
       %{events: events} do
    emit_stop(events, "agt_1")
    emit_stop(events, {"agt_1", "C1"})
    emit_stop(events, {"agt_1", "C2"})

    assert :ok = Wardrik.EventLog.delete(events, [{"agt_1", "C1"}])

    assert sequences(events, [{"agt_1", "C1"}]) == []
    assert sequences(events, [{"agt_1", nil}]) == ["000000000001"]
    assert sequences(events, [{"agt_1", "C2"}]) == ["000000000001"]
  end

  test "deletes the agent's own log without its conversations'", %{events: events} do
    emit_stop(events, "agt_1")
    emit_stop(events, {"agt_1", "C1"})

    assert :ok = Wardrik.EventLog.delete(events, [{"agt_1", nil}])

    assert sequences(events, [{"agt_1", nil}]) == []
    assert sequences(events, [{"agt_1", "C1"}]) == ["000000000001"]
  end

  test "forgets what a deleted log's agent was doing", %{events: events} do
    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})
    assert %{"pending" => 1} = Wardrik.EventLog.activity(events, "agt_1")

    :ok = Wardrik.EventLog.delete(events, ["agt_1"])

    assert %{"pending" => 0, "doing" => []} = Wardrik.EventLog.activity(events, "agt_1")
  end

  test "starts a deleted log again at sequence 1", %{events: events} do
    for _turn <- 1..3,
        do:
          :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})

    :ok = Wardrik.EventLog.delete(events, ["agt_1"])
    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})

    assert sequences(events, [{"agt_1", nil}]) == ["000000000001"]
  end

  test "deletes a log no event was written to", %{events: events} do
    assert :ok = Wardrik.EventLog.delete(events, ["agt_1", {"agt_2", "C1"}])
  end

  test "follows a log another node writes to, as when an agent moves", %{
    events: events,
    store: store
  } do
    other = elsewhere(events, store)
    interrupted = %{"interrupts" => [%{"id" => "call_1"}]}

    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})

    :ok =
      Wardrik.EventLog.append(events, "agt_1", {"run.interrupted", "agents/agt_1", interrupted})

    assert %{"doing" => [%{"interrupts" => _interrupts}]} =
             Wardrik.EventLog.activity(events, "agt_1")

    assert Wardrik.EventLog.activity(other, "agt_1") == Wardrik.EventLog.activity(events, "agt_1")

    :ok = Wardrik.EventLog.append(other, "agt_1", {"run.completed", "agents/agt_1", %{}})
    assert %{"doing" => []} = Wardrik.EventLog.activity(events, "agt_1")

    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})
    assert %{"pending" => 2} = Wardrik.EventLog.activity(events, "agt_1")
    assert Wardrik.EventLog.activity(other, "agt_1") == Wardrik.EventLog.activity(events, "agt_1")
  end

  test "folds what retention kept when it dropped events this node never read", %{
    events: events,
    store: store
  } do
    other = elsewhere(events, store)
    :ok = Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})
    assert %{"pending" => 1} = Wardrik.EventLog.activity(events, "agt_1")

    :ok = Wardrik.EventLog.append(other, "agt_1", {"message.created", "agents/agt_1", %{}})
    Wardrik.EventLog.trim(other, DateTime.add(DateTime.utc_now(), 1))
    :ok = Wardrik.EventLog.append(other, "agt_1", {"message.created", "agents/agt_1", %{}})
    :ok = Wardrik.EventLog.append(other, "agt_1", {"message.created", "agents/agt_1", %{}})

    assert %{"pending" => 2} = Wardrik.EventLog.activity(events, "agt_1")
  end

  # A second events instance over the same store stands in for another node.
  defp elsewhere(events, store) do
    other = :"#{events} elsewhere"

    start_supervised!({Wardrik.EventLog, name: other, store: store, deployment: "test"},
      id: other
    )

    other
  end

  test "sends live events to the log's stream, and keeps them nowhere", %{events: events} do
    :ok = Wardrik.EventLog.subscribe(events, ["agt_1"])
    span = WardrikCore.Span.root()
    emit(events, "agt_1", [:message, :delta], %{kind: :content, span: span, text: "Hi"})

    assert_receive {Wardrik.EventLog, {"agt_1", nil},
                    %{"type" => "wardrik.message.delta"} = delta}

    refute Map.has_key?(delta, "sequence")
    assert sequences(events, ["agt_1"]) == []
  end

  test "sends kept events to the stream with their place in the log", %{events: events} do
    :ok = Wardrik.EventLog.subscribe(events, ["agt_1"])
    emit_stop(events, "agt_1")

    assert_receive {Wardrik.EventLog, {"agt_1", nil},
                    %{"type" => "wardrik.agent.stopped", "sequence" => "000000000001"}}
  end

  test "writes what the host appends into a log, as it writes core's", %{events: events} do
    :ok = Wardrik.EventLog.subscribe(events, ["agt_1"])
    data = %{"trigger" => %{"name" => "daily"}, "status" => "asked"}

    assert :ok =
             Wardrik.EventLog.append(
               events,
               {"agt_1", nil},
               {"trigger.fired", "triggers/daily", data}
             )

    assert_receive {Wardrik.EventLog, {"agt_1", nil},
                    %{
                      "type" => "wardrik.trigger.fired",
                      "subject" => "triggers/daily",
                      "source" => "wardrik://test/agents/agt_1",
                      "agent" => "agt_1",
                      "sequence" => "000000000001",
                      "data" => ^data
                    } = event}

    valid = valid!(event)
    refute Map.has_key?(valid, "conversation")
  end

  test "names the agent and conversation of a conversation's event", %{events: events} do
    :ok = Wardrik.EventLog.subscribe(events, ["a/b c%"])
    emit_stop(events, {"a/b c%", "C/1"})

    assert_receive {Wardrik.EventLog, {"a/b c%", "C/1"}, event}

    assert %{
             "agent" => "a/b c%",
             "conversation" => "C/1",
             "source" => "wardrik://test/agents/a%2Fb%20c%25"
           } = valid!(event)
  end

  test "takes the next number when another writer took this one", %{events: events, store: store} do
    emit_stop(events, "agt_1")
    taken = Wardrik.Store.scope(store, "wardrik_events")

    {:ok, _vsn} =
      Wardrik.Store.put(
        taken,
        "events/agt_1/000000000002",
        %{"sequence" => "000000000002"},
        if_vsn: nil
      )

    emit_stop(events, "agt_1")

    assert sequences(events, ["agt_1"]) == ["000000000001", "000000000002", "000000000003"]
  end

  test "keeps trying while other writers take the next number, as nodes writing at once do", %{
    events: events
  } do
    taken = :counters.new(1, [])

    stub(Wardrik.Store, :put, fn store, key, value, opts ->
      if String.starts_with?(key, "events/") and :counters.get(taken, 1) < 3 do
        :counters.add(taken, 1, 1)
        {:error, :conflict}
      else
        call_original(Wardrik.Store, :put, [store, key, value, opts])
      end
    end)

    emit_stop(events, "agt_1")

    assert sequences(events, ["agt_1"]) == ["000000000001"]
  end

  test "reads past a number no event was written at, once the event after it is a minute old", %{
    events: events,
    store: store
  } do
    emit_stop(events, "agt_1")
    taken = Wardrik.Store.scope(store, "wardrik_events")
    minutes_ago = DateTime.add(DateTime.utc_now(), -2, :minute)
    written = %{"sequence" => "000000000003", "time" => DateTime.to_iso8601(minutes_ago)}
    {:ok, _vsn} = Wardrik.Store.put(taken, "events/agt_1/000000000003", written, if_vsn: nil)

    assert sequences(events, ["agt_1"]) == ["000000000001", "000000000003"]

    {:ok, read} = Log.read(taken, {"agt_1", nil}, after: 1, limit: 1)
    assert [%{"sequence" => "000000000003"}] = read
  end

  test "stops at a number no event was written at while it may still be written", %{
    events: events,
    store: store
  } do
    emit_stop(events, "agt_1")
    taken = Wardrik.Store.scope(store, "wardrik_events")
    now = DateTime.to_iso8601(DateTime.utc_now())
    written = %{"sequence" => "000000000003", "time" => now}
    {:ok, _vsn} = Wardrik.Store.put(taken, "events/agt_1/000000000003", written, if_vsn: nil)

    assert sequences(events, ["agt_1"]) == ["000000000001"]
  end

  test "keeps nothing for a log it couldn't list", %{events: events} do
    logged = capture_log(fn -> failing(fn -> emit_stop(events, "agt_1") end) end)
    assert logged =~ ~s(Couldn't keep wardrik.agent.stopped for {"agt_1", nil})

    emit_stop(events, "agt_1")

    assert sequences(events, ["agt_1"]) == ["000000000001"]
  end

  test "leaves no gap when an event's write fails", %{events: events} do
    emit_stop(events, "agt_1")
    logged = capture_log(fn -> failing(fn -> emit_stop(events, "agt_1") end) end)
    assert logged =~ "Couldn't keep wardrik.agent.stopped"

    emit_stop(events, "agt_1")

    assert sequences(events, ["agt_1"]) == ["000000000001", "000000000002"]
  end

  test "keeps an event whose first write fails", %{events: events} do
    emit_stop(events, "agt_1")
    failing_once()

    logged = capture_log(fn -> emit_stop(events, "agt_1") end)
    assert logged =~ "Retrying to keep wardrik.agent.stopped"
    refute logged =~ "Couldn't keep"

    assert sequences(events, ["agt_1"]) == ["000000000001", "000000000002"]
  end

  describe "covers?/2" do
    test "an agent covers its own log and its conversations'" do
      assert Wardrik.EventLog.covers?("agt_1", {"agt_1", nil})
      assert Wardrik.EventLog.covers?("agt_1", {"agt_1", "C1"})
      refute Wardrik.EventLog.covers?("agt_1", {"agt_10", nil})
      refute Wardrik.EventLog.covers?("agt_10", {"agt_1", "0"})
    end

    test "a log covers only itself" do
      assert Wardrik.EventLog.covers?({"agt_1", "C1"}, {"agt_1", "C1"})
      assert Wardrik.EventLog.covers?({"agt_1", nil}, {"agt_1", nil})
      refute Wardrik.EventLog.covers?({"agt_1", nil}, {"agt_1", "C1"})
      refute Wardrik.EventLog.covers?({"agt_1", "C1"}, {"agt_1", "C2"})
    end

    test ":all covers every log" do
      assert Wardrik.EventLog.covers?(:all, {"agt_1", nil})
      assert Wardrik.EventLog.covers?(:all, {"agt_2", "C1"})
    end
  end

  describe "reading" do
    setup %{events: events} do
      for log <- ["agt_1", {"agt_1", "C1"}, "agt_10", "agt_2"],
          _n <- 1..2,
          do: emit_stop(events, log)

      :ok
    end

    test "starts a reader at the end of each log an agent covers", %{events: events} do
      cursor = Wardrik.EventLog.head(events, ["agt_1"])
      assert {:ok, head} = Cursor.decode(cursor)
      assert head == %{{"agt_1", nil} => 2, {"agt_1", "C1"} => 2}

      assert {:ok, %{events: []}} =
               Wardrik.EventLog.page(events, ["agt_1"],
                 after: Wardrik.EventLog.head(events, ["agt_1"])
               )
    end

    test "finds the end of a log it writes in as many reads, however long the log", %{
      events: events
    } do
      few = count_lookups(fn -> Wardrik.EventLog.head(events, [{"agt_1", "C1"}]) end)

      for _n <- 1..40, do: emit_stop(events, {"agt_1", "C1"})

      assert count_lookups(fn -> Wardrik.EventLog.head(events, [{"agt_1", "C1"}]) end) == few
      assert few <= 2
    end

    test "pages through every log an agent covers, and no other agent's", %{events: events} do
      assert {:ok, %{events: first, next: next}} =
               Wardrik.EventLog.page(events, ["agt_1"], limit: 3)

      assert [_, _, _] = first

      assert {:ok, %{events: rest}} = Wardrik.EventLog.page(events, ["agt_1"], after: next)
      assert [_] = rest

      read = first ++ rest
      assert Enum.all?(read, &(&1["source"] == "wardrik://test/agents/agt_1"))

      conversations = Enum.map(read, & &1["conversation"])

      assert Enum.frequencies(conversations) == %{
               nil => 2,
               "C1" => 2
             }
    end

    test "reads only the exact logs named", %{events: events} do
      assert [_, _] = sequences(events, [{"agt_1", "C1"}])
      assert [_, _, _, _] = sequences(events, [{"agt_1", "C1"}, {"agt_2", nil}])
      assert [] = sequences(events, [{"agt_1", "C2"}, {"agt", nil}])
    end

    test "reads several agents together", %{events: events} do
      assert [_, _, _, _, _, _, _, _] = sequences(events, ["agt_1", "agt_10", "agt_2"])
    end

    test "says which events aren't started" do
      assert_raise ArgumentError, ~r/^MyApp.Missing isn't started/, fn ->
        Wardrik.EventLog.head(MyApp.Missing, ["agt_1"])
      end
    end

    test "reads each log once, however many resources cover it", %{events: events} do
      assert [_, _, _, _] = sequences(events, ["agt_1", {"agt_1", "C1"}, "agt_1"])
    end

    test "refuses a cursor it didn't write", %{events: events} do
      assert {:error, :invalid_cursor} =
               Wardrik.EventLog.page(events, ["agt_1"], after: "not a cursor")

      for json <- [
            ~s({"agt_1": 1}),
            ~s([["agt_1", null, -1]]),
            ~s([["agt_1", 1, 1]]),
            ~s([[null, null, 1]]),
            ~s([["agt_1", 1]]),
            "[1]"
          ] do
        cursor = Base.url_encode64(json, padding: false)
        assert {:error, :invalid_cursor} = Cursor.decode(cursor)
      end
    end
  end

  describe "IDs holding any text" do
    @odd [{"a/b", nil}, {"a/b", "c/d"}, {"a%2Fb", "%"}, {"a b+c", "x y"}, {"a", "b/c"}]

    test "round-trip through the store's keys, the logs and cursors", %{
      events: events,
      store: store
    } do
      for log <- @odd, do: emit_stop(events, log)

      logs =
        store
        |> Wardrik.Store.scope("wardrik_events")
        |> Log.logs()
        |> Enum.sort()

      assert logs == Enum.sort(@odd)

      for log <- @odd do
        assert sequences(events, [log]) == ["000000000001"]
        cursor = Wardrik.EventLog.head(events, [log])
        assert {:ok, %{^log => 1}} = Cursor.decode(cursor)
      end

      cursor = Wardrik.EventLog.head(events, @odd)
      assert {:ok, head} = Cursor.decode(cursor)
      assert head == Map.new(@odd, &{&1, 1})
      encoded = Cursor.encode(head)
      assert {:ok, ^head} = Cursor.decode(encoded)
    end

    test "keep each agent's logs apart from an agent whose ID starts the same", %{
      events: events,
      store: store
    } do
      for log <- @odd, do: emit_stop(events, log)
      logs = Wardrik.Store.scope(store, "wardrik_events")

      sorted =
        logs
        |> Log.logs("a/b")
        |> Enum.sort()

      assert sorted == [{"a/b", nil}, {"a/b", "c/d"}]
      assert Log.logs(logs, "a") == [{"a", "b/c"}]
      assert [_, _] = sequences(events, ["a/b"])
      assert [_] = sequences(events, ["a"])
    end
  end
end
