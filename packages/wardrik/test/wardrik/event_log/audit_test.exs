defmodule Wardrik.EventLog.AuditTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.EventLog.Test.Events
  import Wardrik.EventLog.Test.Protocol

  alias Wardrik.Principal

  setup :start_events

  defp forget(agent),
    do: {"agent.forgotten", "agents/" <> agent, %{"agent" => %{"id" => agent}}}

  test "records who changed what, and who acted for them", %{events: events} do
    actor = %Principal{id: "acme/@jon", attributes: %{name: "Jon"}}
    assistant = %Principal{id: "acme/agent/helper"}

    assert :ok =
             Wardrik.EventLog.record(events, forget("agt_1"),
               actor: actor,
               assumed_by: [assistant]
             )

    assert :ok = Wardrik.EventLog.record(events, forget("agt_2"))

    assert %{events: [first, second], next: 2} = Wardrik.EventLog.audit(events)

    assert %{
             "source" => "wardrik://test/audit",
             "subject" => "agents/agt_1",
             "sequence" => "000000000001",
             "data" => %{
               "agent" => %{"id" => "agt_1"},
               "actor" => %{"id" => "acme/@jon", "name" => "Jon"},
               "assumed_by" => [%{"id" => "acme/agent/helper"}]
             }
           } = valid!(first)

    refute Map.has_key?(valid!(second)["data"], "actor")
  end

  test "pages through the changes", %{events: events} do
    for agent <- ["agt_1", "agt_2", "agt_3"],
        do: :ok = Wardrik.EventLog.record(events, forget(agent))

    assert %{events: [_, _], next: 2} = Wardrik.EventLog.audit(events, limit: 2)

    assert %{events: [%{"sequence" => "000000000003"}], next: 3} =
             Wardrik.EventLog.audit(events, after: 2)

    assert %{events: [], next: 3} = Wardrik.EventLog.audit(events, after: 3)
  end

  test "pages back from the newest change", %{events: events} do
    assert %{events: []} = Wardrik.EventLog.audit(events, order: :newest)

    for agent <- ["agt_1", "agt_2", "agt_3"],
        do: :ok = Wardrik.EventLog.record(events, forget(agent))

    assert %{events: [third, second], next: 2} =
             Wardrik.EventLog.audit(events, order: :newest, limit: 2)

    assert %{"sequence" => "000000000003"} = valid!(third)
    assert %{"sequence" => "000000000002"} = second

    assert %{events: [%{"sequence" => "000000000001"}], next: 1} =
             Wardrik.EventLog.audit(events, order: :newest, before: 2)

    assert %{events: []} = Wardrik.EventLog.audit(events, order: :newest, before: 1)
  end

  test "stops at the oldest change kept when it pages back", %{events: events} do
    :ok = Wardrik.EventLog.record(events, forget("agt_1"))
    :ok = Wardrik.EventLog.trim(events, DateTime.add(DateTime.utc_now(), 1, :day))
    :ok = Wardrik.EventLog.record(events, forget("agt_2"))

    assert %{events: [%{"subject" => "agents/agt_2"}], next: next} =
             Wardrik.EventLog.audit(events, order: :newest)

    assert %{events: []} = Wardrik.EventLog.audit(events, order: :newest, before: next)
  end

  test "keeps its numbers apart from an agent named audit", %{events: events} do
    emit_stop(events, "audit")
    :ok = Wardrik.EventLog.record(events, forget("audit"))

    assert sequences(events, ["audit"]) == ["000000000001"]
    assert %{events: [%{"sequence" => "000000000001"}]} = Wardrik.EventLog.audit(events)
  end

  test "says so when the changes asked for were trimmed", %{events: events} do
    :ok = Wardrik.EventLog.record(events, forget("agt_1"))
    :ok = Wardrik.EventLog.trim(events, DateTime.add(DateTime.utc_now(), 1, :day))

    assert %{events: [dropped], next: 1} = Wardrik.EventLog.audit(events)

    assert %{"type" => "wardrik.events.dropped", "source" => "wardrik://test/audit"} =
             valid!(dropped)
  end

  test "returns the store's refusal", %{events: events} do
    expect(Wardrik.Store, :put, fn _store, _key, _value, _opts -> {:error, :down} end)

    assert {:error, :down} = Wardrik.EventLog.record(events, forget("agt_1"))
  end
end
