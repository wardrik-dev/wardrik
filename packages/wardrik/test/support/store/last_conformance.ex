defmodule Wardrik.Store.LastConformance do
  @moduledoc """
  The tests every adapter that implements `c:Wardrik.Store.Adapter.last/3` passes, run on the store
  under `:store`.
  """

  defmacro __using__(_opts) do
    quote do
      import Wardrik.Store.Conformance, only: [unique_key: 1]

      describe "a Wardrik.Store finding the last key" do
        setup %{store: store}, do: %{scoped: Wardrik.Store.scope(store, "conformance")}

        test "says it can", %{scoped: store} do
          assert Wardrik.Store.last?(store)
        end

        test "finds the greatest key directly under a prefix", %{scoped: store} = context do
          prefix = unique_key(context) <> "/"

          for key <- ["000000000002", "000000000010", "000000000009", "zz/000000000099"],
              do: {:ok, _vsn} = Wardrik.Store.put(store, prefix <> key, 1)

          {:ok, _vsn} = Wardrik.Store.put(store, prefix <> "~", 1)
          {:ok, _vsn} = Wardrik.Store.put(store, String.trim_trailing(prefix, "/") <> "0", 1)

          assert Wardrik.Store.last(store, prefix) == prefix <> "~"

          assert Wardrik.Store.last(store, prefix, before: prefix <> ":") ==
                   prefix <> "000000000010"

          assert Wardrik.Store.last(store, prefix, before: prefix <> "000000000010") ==
                   prefix <> "000000000009"
        end

        test "passes over keys nested under ones it's looking for", %{scoped: store} = context do
          prefix = unique_key(context) <> "/"
          {:ok, _vsn} = Wardrik.Store.put(store, prefix <> "000000000001", 1)
          {:ok, _vsn} = Wardrik.Store.put(store, prefix <> "5/000000000001", 1)
          {:ok, _vsn} = Wardrik.Store.put(store, prefix <> "000000000001/a", 1)

          assert Wardrik.Store.last(store, prefix, before: prefix <> ":") ==
                   prefix <> "000000000001"
        end

        test "returns nil where no key is directly under the prefix",
             %{scoped: store} = context do
          prefix = unique_key(context) <> "/"
          {:ok, _vsn} = Wardrik.Store.put(store, prefix <> "a/b", 1)

          assert Wardrik.Store.last(store, prefix) == nil
          assert Wardrik.Store.last(store, prefix <> "x/") == nil
        end

        test "matches a prefix as written, with no wildcards", %{scoped: store} = context do
          base = unique_key(context)

          for key <- ["a_b", "axb", "a%b", "a\\b"],
              do: {:ok, _vsn} = Wardrik.Store.put(store, base <> key, 1)

          assert Wardrik.Store.last(store, base <> "a_") == base <> "a_b"
          assert Wardrik.Store.last(store, base <> "a%") == base <> "a%b"
          assert Wardrik.Store.last(store, base <> "a\\") == base <> "a\\b"
        end

        test "compares keys of any characters byte by byte", %{scoped: store} = context do
          prefix = unique_key(context) <> "/"

          for key <- ["a b", "ü✓", "Z", "a+b"],
              do: {:ok, _vsn} = Wardrik.Store.put(store, prefix <> key, 1)

          assert Wardrik.Store.last(store, prefix) == prefix <> "ü✓"
          assert Wardrik.Store.last(store, prefix, before: prefix <> "ü") == prefix <> "a+b"
        end
      end
    end
  end
end
