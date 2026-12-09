defmodule WardrikCore.CrashedTest do
  use ExUnit.Case, async: false

  @model "anthropic:claude-haiku-4-5"

  setup do
    backend = {WardrikCore.Backends.MemoryStore, name: :crashed_test}
    start_supervised!({WardrikCore.Backends.MemoryStore, name: :crashed_test})

    start_supervised!(
      {WardrikCore,
       name: CrashedTest, prefix: "crashed/", backend: backend, crash_threshold_count: 1}
    )

    :ok
  end

  test "says why and when an agent crashed for good" do
    {:ok, agent} = WardrikCore.start_agent(CrashedTest, agent_id: "triage", model: @model)
    ref = Process.monitor(agent)

    # The agent has no clause for this call, so it raises.
    catch_exit(GenServer.call(agent, :no_such_request))
    assert_receive {:DOWN, ^ref, :process, ^agent, _reason}

    # The crash is saved as the agent stops, before it goes down.
    assert {:ok, %{reason: "function_clause", at: %DateTime{}}} =
             WardrikCore.fetch_crash(CrashedTest, "triage")
  end

  test "is :error for an agent that runs, and for one that doesn't exist" do
    {:ok, _agent} = WardrikCore.start_agent(CrashedTest, agent_id: "fine", model: @model)

    assert WardrikCore.fetch_crash(CrashedTest, "fine") == :error
    assert WardrikCore.fetch_crash(CrashedTest, "nobody") == :error
  end
end
