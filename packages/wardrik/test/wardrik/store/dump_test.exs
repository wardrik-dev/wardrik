defmodule Wardrik.Store.DumpTest do
  use ExUnit.Case, async: true

  alias Wardrik.Store
  alias Wardrik.Store.Dump

  defp store(context, name) do
    store = Store.ETS.new(name: :"dump #{name} #{context.test}")
    start_supervised!({Store, store}, id: name)
    store
  end

  defp fill(store) do
    settings = Store.scope(store, "settings")
    {:ok, _vsn} = Store.put(settings, "theme", %{"name" => "Größe, 日本", "size" => 2})
    nested = Store.scope(settings, "nested")
    for n <- 1..250, do: {:ok, _vsn} = Store.put(nested, "key/#{n}", n)
    settings
  end

  defp contents(store) do
    store
    |> Store.list_paths()
    |> Enum.sort()
    |> Enum.map(fn {path, _vsn} -> lookup(store, path) end)
  end

  defp read(store, opts \\ []) do
    store
    |> Dump.read(opts)
    |> Enum.to_list()
  end

  defp lookup(store, path) do
    [{^path, text, _vsn}] = Store.lookup_paths(store, [path])
    {path, JSON.decode!(text)}
  end

  test "writes what it read, in ASCII, into another store", context do
    from = store(context, :from)
    to = store(context, :to)
    settings = fill(from)

    lines = read(settings, about: %{"release" => "1.2.3"})
    assert Enum.all?(lines, &(String.ends_with?(&1, "\n") and List.ascii_printable?(line(&1))))
    assert {:ok, %{"release" => "1.2.3"}} = Dump.check(lines)

    assert Dump.write(to, lines) == {:ok, 251}
    assert contents(to) == contents(from)
  end

  defp line(text) do
    text
    |> String.trim_trailing("\n")
    |> String.to_charlist()
  end

  test "holds what was written, changed and deleted while it was read", context do
    from = store(context, :from)
    to = store(context, :to)
    settings = fill(from)
    nested = Store.scope(settings, "nested")

    lines =
      settings
      |> Dump.read()
      |> Stream.each(fn line ->
        if line =~ "key/77\"" and not (line =~ "changed") do
          {:ok, _vsn} = Store.put(nested, "key/1", "changed")
          {:ok, _vsn} = Store.put(nested, "new", "added")
          :ok = Store.delete(nested, "key/2")
        end
      end)
      |> Enum.to_list()

    assert {:ok, 251} = Dump.write(to, lines)
    assert contents(to) == contents(from)
  end

  test "ends with an error when the store never holds still", context do
    from = store(context, :from)
    settings = fill(from)

    lines =
      settings
      |> Dump.read(settle: 1)
      |> Stream.each(fn _line ->
        {:ok, _vsn} = Store.put(settings, "busy", System.unique_integer())
      end)
      |> Enum.to_list()

    assert {:error, why} = Dump.check(lines)
    assert why =~ "kept changing"
  end

  test "refuses what isn't a whole dump, and a store that holds data", context do
    from = store(context, :from)
    to = store(context, :to)
    fill(from)
    lines = read(from)

    for broken <- [
          [],
          Enum.drop(lines, -1),
          Enum.drop(lines, 1),
          ["hello\n"],
          [~s({"wardrik_dump": 99}\n)]
        ] do
      assert {:error, _why} = Dump.write(to, broken)
      assert contents(to) == []
    end

    assert {:error, why} = Dump.write(from, lines)
    assert why =~ "already holds data"
  end
end
