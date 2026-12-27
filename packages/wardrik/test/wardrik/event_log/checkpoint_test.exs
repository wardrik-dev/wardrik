defmodule Wardrik.EventLog.CheckpointTest do
  use ExUnit.Case, async: true

  import Wardrik.EventLog.Test.Events

  alias Wardrik.Test.CountingStore

  defp start_nodes(context) do
    store =
      context.test
      |> then(&:"store #{&1}")
      |> CountingStore.new()

    start_supervised!({Wardrik.Store, store}, id: store.config)
    writer = :"writer #{context.test}"
    reader = :"reader #{context.test}"

    for name <- [writer, reader],
        do: start_supervised!({Wardrik.EventLog, name: name, store: store}, id: name)

    {store, writer, reader}
  end

  defp create_messages(events, log, count) do
    for n <- 1..count//1 do
      message = {"message.created", "agents/agt_1", %{"message" => %{"id" => "msg_#{n}"}}}
      :ok = Wardrik.EventLog.append(events, log, message)
    end
  end

  defp measure_first_write(events, log) do
    test = self()

    keys =
      CountingStore.count_keys(fn ->
        reads = CountingStore.count_reads(fn -> emit_stop(events, log) end)
        send(test, {:reads, reads})
      end)

    assert_received {:reads, reads}
    {reads, keys}
  end

  test "a node's first write to a long log reads as much as its first write to a short one",
       context do
    {_store, writer, reader} = start_nodes(context)
    short = {"agt_1", "short"}
    long = {"agt_1", "long"}
    create_messages(writer, short, 10)
    create_messages(writer, long, 1000)

    {short_reads, short_keys} = measure_first_write(reader, short)
    {long_reads, long_keys} = measure_first_write(reader, long)

    assert long_reads <= short_reads
    assert long_keys <= short_keys
    assert %{"pending" => 1000} = Wardrik.EventLog.activity(reader, long)
    assert %{"pending" => 10} = Wardrik.EventLog.activity(reader, short)
  end

  test "folds from the checkpoint to the same activity as folding the whole log", context do
    {_store, writer, reader} = start_nodes(context)
    create_messages(writer, "agt_1", 150)
    tool = %{"tool" => %{"name" => "search", "call" => %{"id" => "call_1"}}}
    :ok = Wardrik.EventLog.append(writer, "agt_1", {"tool_call.started", "agents/agt_1", tool})

    folded =
      writer
      |> Wardrik.EventLog.view("agt_1", Wardrik.EventLog.Activity)
      |> elem(0)

    activity = Wardrik.EventLog.activity(reader, "agt_1")
    assert activity == Wardrik.EventLog.activity(writer, "agt_1")
    assert Map.delete(activity, "since") == Map.delete(folded, "since")
    assert %{"pending" => 150, "doing" => [%{"type" => "wardrik.tool_call.started"}]} = activity
  end

  test "deleting a log removes its checkpoint", context do
    {store, writer, _reader} = start_nodes(context)
    create_messages(writer, "agt_1", 100)
    create_messages(writer, {"agt_1", "C1"}, 100)
    create_messages(writer, "agt_2", 100)

    activity = Wardrik.Store.scope(store, "wardrik_activity")

    saved =
      activity
      |> Wardrik.Store.keys()
      |> Enum.sort()

    assert saved == ["activity/agt_1", "activity/agt_1/C1", "activity/agt_2"]

    assert :ok = Wardrik.EventLog.delete(writer, ["agt_1"])
    assert Wardrik.Store.keys(activity) == ["activity/agt_2"]
  end
end
