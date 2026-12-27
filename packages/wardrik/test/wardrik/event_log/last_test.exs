defmodule Wardrik.EventLog.LastTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.EventLog.Test.Events

  alias Wardrik.EventLog.Cursor
  alias Wardrik.Test.CountingStore
  alias Wardrik.Test.FailingStore

  defp start_nodes(store, context) do
    start_supervised!({Wardrik.Store, store}, id: store.config)
    writer = :"writer #{context.test}"
    reader = :"reader #{context.test}"

    for name <- [writer, reader],
        do: start_supervised!({Wardrik.EventLog, name: name, store: store}, id: name)

    {writer, reader}
  end

  defp read_head(events, resources) do
    {:ok, head} =
      events
      |> Wardrik.EventLog.head(resources)
      |> Cursor.decode()

    head
  end

  defp count_head_reads(events, resources),
    do: CountingStore.count_reads(fn -> Wardrik.EventLog.head(events, resources) end)

  test "finds the end of a log in one read on a node that never wrote it, however long the log",
       context do
    {writer, reader} =
      context.test
      |> then(&:"store #{&1}")
      |> CountingStore.new()
      |> start_nodes(context)

    log = {"agt_1", "C1"}
    emit_stop(writer, log)
    short = count_head_reads(reader, [log])

    for _n <- 1..300, do: emit_stop(writer, log)

    assert count_head_reads(reader, [log]) == short
    assert short == 2
    assert read_head(reader, [log]) == %{log => 301}
  end

  test "finds the end of an agent's own log past its conversations, read by any search",
       context do
    counting = :"counting #{context.test}"
    failing = :"failing #{context.test}"
    stores = [CountingStore.new(counting), FailingStore.new(failing)]

    for store <- stores do
      {writer, reader} = start_nodes(store, %{test: :"#{context.test} #{store.adapter}"})

      for _n <- 1..3, do: emit_stop(writer, "agt_1")

      for conversation <- ["C1", "1700000000.1", "000000000099", "-x", "%2Fa"],
          _n <- 1..5,
          do: emit_stop(writer, {"agt_1", conversation})

      assert %{{"agt_1", nil} => 3, {"agt_1", "C1"} => 5, {"agt_1", "000000000099"} => 5} =
               read_head(reader, ["agt_1"])

      emit_stop(reader, "agt_1")
      assert read_head(writer, [{"agt_1", nil}]) == %{{"agt_1", nil} => 4}
    end
  end

  test "starts a deleted log again at sequence 1, read by any search", context do
    counting = :"counting #{context.test}"
    failing = :"failing #{context.test}"
    stores = [CountingStore.new(counting), FailingStore.new(failing)]

    for store <- stores do
      {writer, reader} = start_nodes(store, %{test: :"#{context.test} #{store.adapter}"})

      for _n <- 1..3, do: emit_stop(writer, "agt_1")
      :ok = Wardrik.EventLog.delete(writer, ["agt_1"])
      emit_stop(writer, "agt_1")

      assert read_head(reader, ["agt_1"]) == %{{"agt_1", nil} => 1}
    end
  end

  test "finds the end of a log retention emptied", context do
    {writer, reader} =
      context.test
      |> then(&:"store #{&1}")
      |> CountingStore.new()
      |> start_nodes(context)

    for _n <- 1..3, do: emit_stop(writer, "agt_1")
    Wardrik.EventLog.trim(writer, DateTime.add(DateTime.utc_now(), 1))

    assert read_head(reader, ["agt_1"]) == %{{"agt_1", nil} => 3}

    emit_stop(reader, "agt_1")
    assert read_head(writer, ["agt_1"]) == %{{"agt_1", nil} => 4}
  end

  test "finds the end of a log it writes in as many reads, however long the log, by galloping",
       context do
    {writer, _reader} =
      context.test
      |> then(&:"store #{&1}")
      |> FailingStore.new()
      |> start_nodes(context)

    log = {"agt_1", "C1"}
    emit_stop(writer, log)
    few = count_gets(fn -> Wardrik.EventLog.head(writer, [log]) end)

    for _n <- 1..40, do: emit_stop(writer, log)

    assert count_gets(fn -> Wardrik.EventLog.head(writer, [log]) end) == few
    assert few <= 2
    assert read_head(writer, [log]) == %{log => 41}
  end

  defp count_gets(fun) do
    test = self()

    stub(Wardrik.Store, :get, fn store, key ->
      send(test, :get)
      call_original(Wardrik.Store, :get, [store, key])
    end)

    fun.()
    count_received(0)
  end

  defp count_received(count) do
    receive do
      :get -> count_received(count + 1)
    after
      0 -> count
    end
  end
end
