defmodule Wardrik.EventLog.SubscribersClusterTest do
  use ExUnit.Case, async: false

  alias Wardrik.EventLog.Subscribers

  @group :wardrik_subscribers_cluster_test
  @slow_replication [
    replicated_sender_flush_interval: 200,
    replicated_pg_receiver_flush_interval: 200
  ]

  setup_all do
    other = Wardrik.Test.Peer.start()
    group_opts = [name: @group, log: false] ++ @slow_replication
    start_supervised!({Group, group_opts})
    :ok = Wardrik.Test.Peer.start_group(other, group_opts)
    %{other: other}
  end

  test "an event another node publishes reaches a subscriber as soon as it subscribes",
       %{other: other} do
    event = %{"type" => "wardrik.agent.stopped"}
    :ok = Subscribers.subscribe(@group, ["agt_1"])

    :ok = :erpc.call(other, Subscribers, :publish, [@group, {"agt_1", nil}, event])

    assert_receive {Wardrik.EventLog, {"agt_1", nil}, ^event}, 1_000
  end

  test "a subscriber that adds a conversation gets its events from another node at once",
       %{other: other} do
    event = %{"type" => "wardrik.agent.stopped"}
    :ok = Subscribers.subscribe(@group, [{"agt_2", "C1"}])
    :ok = Subscribers.subscribe(@group, [{"agt_2", "C2"}])

    :ok = :erpc.call(other, Subscribers, :publish, [@group, {"agt_2", "C2"}, event])

    assert_receive {Wardrik.EventLog, {"agt_2", "C2"}, ^event}, 1_000
  end
end
