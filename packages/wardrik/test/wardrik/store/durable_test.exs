defmodule Wardrik.Store.DurableTest do
  use ExUnit.Case, async: true
  use Mimic
  use Wardrik.Store.DurableConformance
  use Wardrik.Store.DurablePagesConformance

  alias Wardrik.Store.Counter
  alias Wardrik.Test.AwakeStore

  @moduletag :capture_log

  setup_all do
    store = Wardrik.Store.ETS.new(name: __MODULE__)
    start_supervised!({Wardrik.Store, store})
    %{store: store}
  end

  test "keeps a server across a restart", %{store: store} do
    supervisor = [name: __MODULE__.Servers, prefix: "counters/", backend: {Durable, store: store}]
    child = {Counter, key: "counter", initial_state: %{count: 0}}

    start_supervised!({DurableServer.Supervisor, supervisor}, id: :servers)
    {:ok, {pid, _meta}} = DurableServer.Supervisor.start_child(__MODULE__.Servers, child)
    assert GenServer.call(pid, :increment) == 1

    stop_supervised!(:servers)
    start_supervised!({DurableServer.Supervisor, supervisor}, id: :servers)
    {:ok, {pid, _meta}} = DurableServer.Supervisor.start_child(__MODULE__.Servers, child)

    assert GenServer.call(pid, :count) == 1
  end

  test "lists without sleeping agents only for DurableServer's background jobs" do
    store = AwakeStore.new(__MODULE__.Awake, self())
    start_supervised!({Wardrik.Store, store}, id: :awake_store)
    backend = {Durable, store: store}

    supervisor = [name: __MODULE__.Listed, prefix: "listed/", backend: backend]

    start_supervised!({DurableServer.Supervisor, [initial_discovery_delay_ms: 0] ++ supervisor})

    assert_receive {:awake_versions, "durable:listed/"}, 5_000
    assert_receive {:awake_versions, "durable:listed/__nodes/"}, 5_000

    {:ok, %{state: state}} = Durable.init_backend(store: store)
    Durable.list_all_objects_stream(state, "all/", error_handler: fn _reason -> :halt end)
    assert_received {:versions, "durable:all/"}
  end

  test "tries a save the store failed again, and keeps the server", %{store: store} do
    supervisor = [name: __MODULE__.Retried, prefix: "retried/", backend: {Durable, store: store}]
    child = {Counter, key: "counter", initial_state: %{count: 0}}
    start_supervised!({DurableServer.Supervisor, supervisor}, id: :retried)
    {:ok, {pid, _meta}} = DurableServer.Supervisor.start_child(__MODULE__.Retried, child)

    Mimic.allow(Wardrik.Store, self(), pid)
    stub(Wardrik.Store, :save, &call_original(Wardrik.Store, :save, [&1, &2, &3]))
    expect(Wardrik.Store, :save, fn _store, _save, _opts -> {:error, :busy} end)

    assert GenServer.call(pid, :increment, 10_000) == 1
    assert Process.alive?(pid)

    saved =
      store
      |> Wardrik.Store.scope("durable")
      |> Wardrik.Store.lookup("retried/counter")

    assert {%{"state" => _state}, _vsn} = saved
  end
end
