defmodule Wardrik.EventLog.SubscribersClusterTest do
  use ExUnit.Case, async: false

  alias Wardrik.EventLog.Subscribers

  @group :wardrik_subscribers_cluster_test
  @slow_replication [
    replicated_sender_flush_interval: 200,
    replicated_pg_receiver_flush_interval: 200
  ]

  setup_all do
    :ok = start_distribution()
    {:ok, other} = start_peer()

    group_opts = [name: @group, log: false] ++ @slow_replication
    start_supervised!({Group, group_opts})

    {:ok, _pid} =
      :erpc.call(other, :supervisor, :start_child, [
        :kernel_safe_sup,
        Group.child_spec(group_opts)
      ])

    :ok = Group.monitor(@group, "ready")
    :ok = :erpc.call(other, Group, :join, [@group, "ready"])
    assert_receive {:group, [%Group.Event{type: :joined, key: "ready"} | _rest], _info}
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

  defp start_distribution do
    {_output, 0} = System.cmd("epmd", ["-daemon"])

    number = System.unique_integer([:positive])
    name = :"wardrik_test_#{number}@127.0.0.1"

    case :net_kernel.start(name, %{name_domain: :longnames}) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  defp start_peer do
    atom = Node.get_cookie()
    cookie = Atom.to_charlist(atom)
    number = System.unique_integer([:positive])
    name = :"wardrik_peer_#{number}"

    {:ok, _peer, other} =
      :peer.start_link(%{
        name: name,
        host: ~c"127.0.0.1",
        longnames: true,
        args: [~c"-setcookie", cookie]
      })

    paths = :code.get_path()
    :ok = :erpc.call(other, :code, :add_paths, [paths])
    {:ok, _apps} = :erpc.call(other, :application, :ensure_all_started, [:elixir])
    {:ok, other}
  end
end
