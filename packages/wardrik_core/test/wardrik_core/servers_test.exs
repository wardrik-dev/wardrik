defmodule WardrikCore.ServersTest do
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog

  @model "anthropic:claude-haiku-4-5"

  setup :set_mimic_global

  setup do
    backend = {WardrikCore.Backends.MemoryStore, name: :servers_test}
    start_supervised!({WardrikCore.Backends.MemoryStore, name: :servers_test})
    start_supervised!({WardrikCore, name: ServersTest, prefix: "servers/", backend: backend})
    :ok
  end

  test "starts an agent while the registry still names its stopped process" do
    taken = :counters.new(1, [])

    stub(DurableServer.Supervisor, :__register_child__, fn supervisor, key, meta ->
      register_once_taken(taken, [supervisor, key, meta])
    end)

    log =
      capture_log(fn ->
        assert {:ok, agent} =
                 WardrikCore.start_agent(ServersTest, agent_id: "triage", model: @model)

        assert Process.alive?(agent)
      end)

    assert :counters.get(taken, 1) == 1
    assert log =~ "the registry still names its last process"
  end

  test "gives back any other failure unchanged" do
    stub(DurableServer.Supervisor, :ensure_started_child, fn _supervisor, _child ->
      {:error, :timeout}
    end)

    child = {WardrikCore.Agent, key: "nobody", initial_state: %{}}
    assert WardrikCore.Servers.ensure_started_child(ServersTest, child) == {:error, :timeout}
  end

  defp register_once_taken(taken, args) do
    case :counters.get(taken, 1) do
      0 ->
        :counters.add(taken, 1, 1)
        {:error, :taken}

      _later ->
        Mimic.call_original(DurableServer.Supervisor, :__register_child__, args)
    end
  end
end
