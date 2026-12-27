defmodule Wardrik.Workflows.EngineClusterTest do
  use ExUnit.Case, async: false

  import Wardrik.Test.Wardrik

  alias Wardrik.Workflows.Engine

  setup_all do
    %{other: Wardrik.Test.Peer.start()}
  end

  setup context do
    started = start_wardrik(context)
    watchers = Module.concat(started.wardrik.name, Workflows.Watchers)

    :ok =
      Wardrik.Test.Peer.start_group(context.other,
        name: watchers,
        log: false,
        replicated_pg_receiver_flush_interval: 200
      )

    on_exit(fn ->
      :erpc.call(context.other, :supervisor, :terminate_child, [
        :kernel_safe_sup,
        {Group, watchers}
      ])
    end)

    Map.put(started, :watchers, watchers)
  end

  test "a change another node makes reaches a watcher as soon as it subscribes", context do
    change = {Engine, %{id: "run_1"}}
    :ok = Engine.subscribe(context.wardrik, "run_1")

    :ok = :erpc.call(context.other, Group, :dispatch, [context.watchers, "run_1", change])

    assert_receive ^change, 1_000
  end
end
