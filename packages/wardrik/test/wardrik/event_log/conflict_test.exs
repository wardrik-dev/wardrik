defmodule Wardrik.EventLog.ConflictTest do
  use ExUnit.Case, async: true

  alias Wardrik.EventLog.Log
  alias Wardrik.Test.FailingStore

  @writers 40
  @appends 25

  defp start_nodes(store, name) do
    start_supervised!({Wardrik.Store, store}, id: store.config)

    nodes = [:"#{name} a", :"#{name} b"]

    for node <- nodes,
        do:
          start_supervised!({Wardrik.EventLog, name: node, store: store, deployment: "test"},
            id: node
          )

    nodes
  end

  defp append_from(nodes) do
    nodes
    |> Stream.cycle()
    |> Stream.take(@writers)
    |> Task.async_stream(&append_many/1,
      max_concurrency: @writers,
      ordered: false,
      timeout: 50_000
    )
    |> Enum.map(fn {:ok, results} -> results end)
    |> List.flatten()
  end

  defp append_many(events) do
    for _n <- 1..@appends,
        do: Wardrik.EventLog.append(events, "agt_1", {"message.created", "agents/agt_1", %{}})
  end

  defp read_sequences(store) do
    prefix = Log.prefix({"agt_1", nil})

    store
    |> Wardrik.Store.scope("wardrik_events")
    |> Wardrik.Store.keys(prefix)
    |> Enum.map(&String.replace_prefix(&1, prefix, ""))
    |> Enum.map(&String.to_integer/1)
    |> Enum.sort()
  end

  test "numbers every event once and with no gaps while two nodes take numbers in one log at once",
       context do
    seeking = :"store #{context.test}"
    galloping = :"failing #{context.test}"
    stores = [Wardrik.Test.Store.new(seeking), FailingStore.new(galloping)]

    for store <- stores do
      results =
        store
        |> start_nodes("#{context.test} #{store.adapter}")
        |> append_from()

      assert Enum.uniq(results) == [:ok]
      assert read_sequences(store) == Enum.to_list(1..(@writers * @appends))
    end
  end
end
