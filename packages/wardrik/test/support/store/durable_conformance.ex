defmodule Wardrik.Store.DurableConformance do
  @moduledoc "The tests `Wardrik.Store.Durable` passes over a store, run on the store under `:store`."

  alias DurableServer.Meta
  alias DurableServer.StoredState
  alias Wardrik.Store.Durable

  @doc "Saves a server of each kind of status, and a node's heartbeat. Returns the keys not asleep."
  def save_statuses(backend, prefix) do
    for status <- [:cordoned, :crashed, :running, :stopped_graceful, :stopped_permanent] do
      meta = Meta.put_status(%Meta{}, status)
      stored = %StoredState{vsn: 1, state: %{}, meta: meta}
      {:ok, _object} = Durable.put_object(backend, "#{prefix}#{status}", stored, [])
    end

    {:ok, _object} = Durable.put_object(backend, prefix <> "__nodes/a", %{"node" => "a"}, [])
    for name <- ~w(__nodes/a cordoned crashed running stopped_graceful), do: prefix <> name
  end

  @doc "Lists the keys under `prefix`, as DurableServer does with `opts`."
  def list_keys(backend, prefix, opts) do
    backend
    |> Durable.list_all_objects_stream(prefix, opts)
    |> Enum.map(& &1.key)
  end

  defmacro __using__(_opts) do
    quote do
      import ExUnit.CaptureLog
      import Wardrik.Store.Conformance, only: [unique_key: 1]
      import Wardrik.Store.DurableConformance, only: [list_keys: 3, save_statuses: 2]

      alias DurableServer.Meta
      alias DurableServer.StoredState
      alias Wardrik.Store.Durable

      describe "a Durable backend" do
        setup %{store: store} do
          {:ok, %{state: backend}} = Durable.init_backend(store: store)
          %{backend: backend}
        end

        test "writes only over the version it was given", %{backend: backend} = context do
          key = unique_key(context)

          {:ok, %{etag: first}} = Durable.put_object(backend, key, 1, [])
          {:ok, %{etag: second}} = Durable.put_object(backend, key, 2, etag: first)

          assert {:error, :conflict} = Durable.put_object(backend, key, 3, etag: first)
          assert {:error, :conflict} = Durable.put_object(backend, key, 3, etag: "not an etag")
          assert {:ok, %{body: 2, etag: ^second}} = Durable.get_object(backend, key, [])
        end

        test "claims a key once", %{backend: backend} = context do
          key = unique_key(context)

          assert {:ok, {:claimed, _etag}} = Durable.try_claim(backend, key, 1)
          assert {:error, :already_claimed} = Durable.try_claim(backend, key, 2)
        end

        test "deletes only the version it was given", %{backend: backend} = context do
          key = unique_key(context)

          {:ok, %{etag: first}} = Durable.put_object(backend, key, 1, [])
          {:ok, _object} = Durable.put_object(backend, key, 2, [])

          assert {:error, :conflict} = Durable.delete_object(backend, key, etag: first)
          assert :ok = Durable.delete_object(backend, key)
          assert {:error, :not_found} = Durable.delete_object(backend, key)
          assert {:error, :not_found} = Durable.get_object(backend, key, [])
        end

        test "updates what's there", %{backend: backend} = context do
          key = unique_key(context)
          {:ok, _object} = Durable.put_object(backend, key, 1, [])

          assert {:ok, %{body: 2}} =
                   Durable.update_object(backend, key, fn %{body: n} -> {:ok, n + 1} end, [])

          assert {:error, :not_found} =
                   Durable.update_object(backend, unique_key(context), &{:ok, &1}, [])
        end

        test "updates again when another writer got there first", %{backend: backend} = context do
          key = unique_key(context)
          {:ok, _object} = Durable.put_object(backend, key, 1, [])

          racing = fn %{body: body} ->
            if body == 1, do: {:ok, _raced} = Durable.put_object(backend, key, 10, [])
            {:ok, body + 1}
          end

          assert {:ok, %{body: 11}} = Durable.update_object(backend, key, racing, [])
        end

        test "gives up updating when other writers keep getting there first",
             %{backend: backend} = context do
          key = unique_key(context)
          {:ok, _object} = Durable.put_object(backend, key, 1, [])

          always_racing = fn %{body: body} ->
            {:ok, _raced} = Durable.put_object(backend, key, body, [])
            {:ok, body}
          end

          assert {:error, :max_retries_exceeded} =
                   Durable.update_object(backend, key, always_racing, max_retries: 2)
        end

        test "round-trips what it encodes", %{store: store} do
          {:ok, %{state: backend} = init} = Durable.init_backend(%{store: store})
          stored = %StoredState{vsn: 1, state: %{"count" => 3}, meta: %Meta{}}

          assert :ok = Durable.ensure_ready(backend)
          assert init.defaults.heartbeat_tracking_mode == :poll
          assert {:ok, encoded} = Durable.encode(backend, stored)
          assert {:ok, %StoredState{state: %{"count" => 3}}} = Durable.decode(backend, encoded)
          assert {:error, :conflict} = Durable.put_object(backend, "a", 1, etag: nil)
        end

        test "lists the keys under a prefix, without their states",
             %{backend: backend} = context do
          prefix = unique_key(context) <> "/"
          {:ok, %{etag: etag}} = Durable.put_object(backend, prefix <> "a", 1, [])

          objects =
            backend
            |> Durable.list_all_objects_stream(prefix, include_objects: true)
            |> Enum.to_list()

          assert [%{key: key, etag: ^etag} = listed] = objects
          assert key == prefix <> "a"
          refute Map.has_key?(listed, :body)
        end

        test "leaves out no state but a sleeping server's when a background job lists",
             %{backend: backend} = context do
          prefix = unique_key(context) <> "/"
          awake = save_statuses(backend, prefix)
          assert awake -- list_keys(backend, prefix, include_objects: true) == []
          assert list_keys(backend, prefix, []) == awake ++ [prefix <> "stopped_permanent"]
        end

        test "keeps a server's state and metadata", %{backend: backend} = context do
          key = unique_key(context)
          stored = %StoredState{vsn: 1, state: %{"count" => 3}, meta: %Meta{}}

          {:ok, _object} = Durable.put_object(backend, key, stored, [])

          assert {:ok, %{body: %StoredState{vsn: 1, state: %{"count" => 3}}}} =
                   Durable.get_object(backend, key, [])
        end

        test "notes a state it can't read, passes it over and refuses to claim it",
             %{
               store: store
             } = context do
          key = unique_key(context)
          {:ok, %{state: backend}} = Durable.init_backend(store: store)
          stored = %StoredState{vsn: 1, state: %{}, meta: %Meta{}}
          unreadable = %{"vsn" => 1, "state" => %{}, "meta" => "x"}
          why = "it isn't in a form this release can read"
          durable = Wardrik.Store.scope(store, "durable")
          {:ok, _vsn} = Wardrik.Store.put(durable, key, unreadable)

          log =
            capture_log(fn ->
              assert {:error, :not_found} = Durable.get_object(backend, key, [])

              assert {:error, {:unreadable, ^why}} = Durable.try_claim(backend, key, stored)
            end)

          assert [_once] = Regex.scan(~r/#{Regex.escape(key)} can't be read/, log)
          assert {:ok, ^why} = Durable.fetch_unreadable_reason(store, key)
          assert :ok = Durable.discard(store, key)
          assert :error = Durable.fetch_unreadable_reason(store, key)
          assert {:ok, {:claimed, _etag}} = Durable.try_claim(backend, key, stored)
        end
      end
    end
  end
end
