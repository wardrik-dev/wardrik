defmodule WardrikCore.SlowStoreTest do
  use ExUnit.Case, async: true

  alias WardrikCore.Backends.MemoryStore
  alias WardrikCore.Test.Echo

  @moduletag :capture_log

  defmodule SlowStore do
    @moduledoc "A memory store that reads an agent's state only once the test lets it, as a busy store can."
    @behaviour DurableServer.StorageBackend

    @impl true
    defdelegate init_backend(opts), to: MemoryStore
    @impl true
    defdelegate ensure_ready(table), to: MemoryStore
    @impl true
    defdelegate list_all_objects_stream(table, prefix, opts), to: MemoryStore
    @impl true
    defdelegate put_object(table, key, body, opts), to: MemoryStore
    @impl true
    defdelegate delete_object(table, key), to: MemoryStore
    @impl true
    defdelegate delete_object(table, key, opts), to: MemoryStore
    @impl true
    defdelegate try_claim(table, key, body), to: MemoryStore
    @impl true
    defdelegate update_object(table, key, update, opts), to: MemoryStore
    @impl true
    defdelegate encode(table, data), to: MemoryStore
    @impl true
    defdelegate decode(table, data), to: MemoryStore

    @impl true
    def get_object(table, key, opts) do
      if String.contains?(key, "agent-") do
        send(WardrikCore.SlowStoreTest, {:reading, self()})

        receive do
          :read -> :ok
        end
      end

      MemoryStore.get_object(table, key, opts)
    end
  end

  @tag timeout: 60_000
  test "an agent whose saved state takes longer than five seconds to read still starts" do
    Process.register(self(), __MODULE__)
    start_supervised!({MemoryStore, name: :slow_store})

    start_supervised!(
      {WardrikCore, name: SlowStore, prefix: "slow/", backend: {SlowStore, name: :slow_store}}
    )

    id = "agent-#{System.unique_integer([:positive])}"

    starting =
      Task.async(fn ->
        WardrikCore.start_agent(SlowStore,
          agent_id: id,
          model: "anthropic:claude-haiku-4-5",
          capabilities: [Echo]
        )
      end)

    assert_receive {:reading, reader}
    ref = starting.ref
    refute_receive {^ref, _started}, 6_000
    send(reader, :read)

    assert {:ok, agent} = Task.await(starting, 30_000)
    assert WardrikCore.whereis(SlowStore, id) == agent
  end
end
