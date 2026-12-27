defmodule Wardrik.DelegationTest do
  use ExUnit.Case, async: true

  alias Wardrik.Test.CountingStore

  setup context do
    {_fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = CountingStore.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        deployment: "test",
        endpoints: endpoints
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{wardrik: wardrik}
  end

  defp append_events(wardrik, agent, count) do
    events = Wardrik.events(wardrik)

    for n <- 1..count//1,
        do: :ok = Wardrik.EventLog.append(events, agent, {"step.completed", "steps/s#{n}", %{}})
  end

  defp ask(wardrik, agent) do
    :ok =
      Wardrik.Delegation.record_ask(wardrik,
        asker: {"acme/front", nil},
        agent: agent,
        message: "msg_" <> agent
      )
  end

  defp count_boot_reads(wardrik) do
    followers = Module.concat(wardrik.name, Followers)
    :ok = Supervisor.terminate_child(followers, Wardrik.Delegation)
    {:ok, pid} = Supervisor.restart_child(followers, Wardrik.Delegation)
    :sys.get_state(pid)
    {:dictionary, dictionary} = Process.info(pid, :dictionary)
    Keyword.fetch!(dictionary, CountingStore)
  end

  test "reads as much at boot for a question to an agent with a long log as with a short one",
       %{wardrik: wardrik} do
    append_events(wardrik, "acme/short", 5)
    ask(wardrik, "acme/short")
    short = count_boot_reads(wardrik)
    :ok = Wardrik.Delegation.delete_agent(wardrik, "acme/short")

    append_events(wardrik, "acme/long", 1_200)
    ask(wardrik, "acme/long")
    long = count_boot_reads(wardrik)

    assert long == short
  end
end
