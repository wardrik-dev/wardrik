defmodule Wardrik.Store.DurableTest do
  use ExUnit.Case, async: true
  use Mimic
  use Wardrik.Store.DurableConformance
  use Wardrik.Store.DurablePagesConformance

  alias Wardrik.Store.Counter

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

  test "tries a save the store failed again, and keeps the server", %{store: store} do
    supervisor = [name: __MODULE__.Retried, prefix: "retried/", backend: {Durable, store: store}]
    child = {Counter, key: "counter", initial_state: %{count: 0}}
    start_supervised!({DurableServer.Supervisor, supervisor}, id: :retried)
    {:ok, {pid, _meta}} = DurableServer.Supervisor.start_child(__MODULE__.Retried, child)

    Mimic.allow(Wardrik.Store, self(), pid)
    stub(Wardrik.Store, :put, &call_original(Wardrik.Store, :put, [&1, &2, &3, &4]))
    expect(Wardrik.Store, :put, fn _store, _key, _value, _opts -> {:error, :busy} end)

    assert GenServer.call(pid, :increment, 10_000) == 1
    assert Process.alive?(pid)

    saved =
      store
      |> Wardrik.Store.scope("durable")
      |> Wardrik.Store.lookup("retried/counter")

    assert {%{"state" => _state}, _vsn} = saved
  end
end
