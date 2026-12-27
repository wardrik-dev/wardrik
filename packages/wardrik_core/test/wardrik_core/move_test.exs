defmodule WardrikCore.MoveTest do
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog

  @model "anthropic:claude-haiku-4-5"

  setup :set_mimic_global

  setup do
    backend = {WardrikCore.Backends.MemoryStore, name: :move_test}
    start_supervised!({WardrikCore.Backends.MemoryStore, name: :move_test})
    start_supervised!({WardrikCore, name: MoveTest, prefix: "move/", backend: backend})
    {:ok, agent} = WardrikCore.start_agent(MoveTest, agent_id: "triage", model: @model)
    %{agent: agent, here: Atom.to_string(node())}
  end

  test "moves an agent while the target's registry still names its last process", context do
    taken = :counters.new(1, [])

    stub(DurableServer.Supervisor, :rehome_child, fn supervisor, child, opts ->
      rehome_once_taken(taken, context.agent, [supervisor, child, opts])
    end)

    log =
      capture_log(fn ->
        assert {:ok, moved} = WardrikCore.move(MoveTest, "triage", to: context.here)
        assert moved != context.agent
      end)

    assert :counters.get(taken, 1) == 1
    assert log =~ "the registry still names its last process"
  end

  test "starts an agent again where it can run when its move fails", context do
    failed = :counters.new(1, [])

    stub(DurableServer.Supervisor, :rehome_child, fn supervisor, child, opts ->
      rehome_once_failed(failed, context.agent, [supervisor, child, opts])
    end)

    assert WardrikCore.move(MoveTest, "triage", to: context.here) == {:error, :shutdown_timeout}
    assert is_pid(WardrikCore.whereis(MoveTest, "triage"))
  end

  test "keeps an agent running when its saved state reads as it was before it stopped",
       context do
    supervisor = Module.concat(MoveTest, Agents)

    %{storage_backend: backend, prefix: prefix} =
      DurableServer.Supervisor.__get_config__(supervisor)

    {:ok, running} =
      DurableServer.fetch_stored_state(backend, %{key: "agents/triage", prefix: prefix})

    stale = :counters.new(1, [])

    stub(DurableServer, :fetch_stored_state, fn store, where, opts ->
      read_once_stale(stale, running, [store, where, opts])
    end)

    capture_log(fn ->
      assert {:error, reason} = WardrikCore.move(MoveTest, "triage", to: context.here)
      assert Wardrik.Reason.message(reason) =~ "Try again in a moment."
    end)

    assert :counters.get(stale, 1) == 1
    assert is_pid(WardrikCore.whereis(MoveTest, "triage"))
  end

  defp rehome_once_taken(taken, agent, args) do
    case :counters.get(taken, 1) do
      0 ->
        :counters.add(taken, 1, 1)
        {:error, {:already_started, {agent, nil}}}

      _later ->
        Mimic.call_original(DurableServer.Supervisor, :rehome_child, args)
    end
  end

  defp rehome_once_failed(failed, agent, [supervisor, _child, _opts] = args) do
    case :counters.get(failed, 1) do
      0 ->
        :counters.add(failed, 1, 1)
        :ok = DurableServer.Supervisor.terminate_child(supervisor, agent)
        {:error, :shutdown_timeout}

      _later ->
        Mimic.call_original(DurableServer.Supervisor, :rehome_child, args)
    end
  end

  defp read_once_stale(stale, running, [_store, _where, [consistent: true]] = args) do
    case :counters.get(stale, 1) do
      0 ->
        :counters.add(stale, 1, 1)
        {:ok, running}

      _later ->
        Mimic.call_original(DurableServer, :fetch_stored_state, args)
    end
  end

  defp read_once_stale(_stale, _running, args),
    do: Mimic.call_original(DurableServer, :fetch_stored_state, args)
end
