defmodule Wardrik.Store.DurablePagesConformance do
  @moduledoc "How `Wardrik.Store.Durable` keeps long lists in pages, run on the store under `:store`."

  defmacro __using__(_opts) do
    quote do
      import ExUnit.CaptureLog
      import Wardrik.Store.Conformance, only: [unique_key: 1]

      alias DurableServer.Meta
      alias DurableServer.StoredState
      alias Wardrik.Store.Durable

      describe "a Durable backend's pages" do
        setup %{store: store} do
          {:ok, %{state: backend}} = Durable.init_backend(store: store)
          %{backend: backend}
        end

        test "keeps long lists in pages, and saves only the pages that changed",
             %{store: store, backend: backend} = context do
          key = unique_key(context)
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
          key = unique_key(context)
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

        test "deletes a state's note with the state", %{store: store} = context do
          key = unique_key(context)
          {:ok, %{state: backend}} = Durable.init_backend(store: store)
          durable = Wardrik.Store.scope(store, "durable")
          {:ok, _vsn} = Wardrik.Store.put(durable, key, %{"vsn" => 1, "meta" => "x"})

          capture_log(fn -> Durable.note(store, key, "it can't be read") end)
          assert {:ok, _why} = Durable.fetch_unreadable_reason(store, key)

          assert :ok = Durable.delete_object(backend, key)
          assert :error = Durable.fetch_unreadable_reason(store, key)
        end

        test "can't read a state whose pages are missing",
             %{store: store, backend: backend} = context do
          key = unique_key(context)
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
  end
end
