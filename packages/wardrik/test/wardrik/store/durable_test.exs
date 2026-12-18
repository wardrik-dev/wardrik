defmodule Wardrik.Store.DurableTest do
  use ExUnit.Case, async: true
  use Wardrik.Store.DurableConformance

  alias DurableServer.Meta
  alias DurableServer.StoredState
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

  describe "pages" do
    setup %{store: store} do
      {:ok, %{state: backend}} = Durable.init_backend(store: store)
      %{backend: backend}
    end

    test "keeps long lists in pages, and saves only the pages that changed",
         %{store: store, backend: backend} = context do
      key = to_string(context.test)
      durable = Wardrik.Store.scope(store, "durable")
      pages = Wardrik.Store.scope(durable, "pages")
      messages = Enum.map(1..40, &%{"text" => "message #{&1}"})
      state = %{"messages" => messages, "checkpoint" => %{"messages" => messages}}
      stored = %StoredState{vsn: 1, state: state, meta: %Meta{}}

      {:ok, _object} = Durable.put_object(backend, key, stored, [])
      first = Wardrik.Store.versions(pages, key <> "/")

      longer = messages ++ [%{"text" => "message 41"}]
      stored = %{stored | state: %{state | "messages" => longer}}
      {:ok, _object} = Durable.put_object(backend, key, stored, [])
      second = Wardrik.Store.versions(pages, key <> "/")

      assert [_, _, _] = first
      assert [_, _, _, _] = second
      assert [_last] = second -- first
      assert {:ok, %{body: %StoredState{state: read}}} = Durable.get_object(backend, key, [])
      assert read == stored.state
    end

    test "keeps a list of pages it no longer uses only until the next save",
         %{store: store, backend: backend} = context do
      key = to_string(context.test)
      durable = Wardrik.Store.scope(store, "durable")
      pages = Wardrik.Store.scope(durable, "pages")
      long = Enum.to_list(1..40)

      {:ok, _object} = Durable.put_object(backend, key, %{"items" => long}, [])
      {:ok, _object} = Durable.put_object(backend, key, %{"items" => [1]}, [])
      assert [] = Wardrik.Store.keys(pages, key <> "/")

      {:ok, _object} = Durable.put_object(backend, key, %{"items" => long}, [])
      assert :ok = Durable.delete_object(backend, key)
      assert [] = Wardrik.Store.keys(pages, key <> "/")
    end

    test "can't read a state whose pages are missing",
         %{store: store, backend: backend} = context do
      key = to_string(context.test)
      durable = Wardrik.Store.scope(store, "durable")
      pages = Wardrik.Store.scope(durable, "pages")
      stored = %StoredState{vsn: 1, state: %{"items" => Enum.to_list(1..40)}, meta: %Meta{}}
      {:ok, _object} = Durable.put_object(backend, key, stored, [])
      [page | _pages] = Wardrik.Store.keys(pages, key <> "/")
      :ok = Wardrik.Store.delete(pages, page)

      capture_log(fn ->
        assert {:error, :not_found} = Durable.get_object(backend, key, [])
      end)

      assert {:ok, "some of the pages it was saved in are missing"} =
               Durable.fetch_unreadable_reason(store, key)
    end
  end
end
