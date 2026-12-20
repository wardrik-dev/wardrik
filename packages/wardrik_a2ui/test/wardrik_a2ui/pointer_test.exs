defmodule WardrikA2UI.PointerTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Pointer

  test "reads into maps and lists, and misses what isn't there" do
    data = %{"rows" => [%{"name" => "Ana"}], "count" => 1}

    assert {:ok, "Ana"} = Pointer.fetch(data, "/rows/0/name")
    assert :error = Pointer.fetch(data, "/rows/1")
    assert :error = Pointer.fetch(data, "/rows/first")
    assert :error = Pointer.fetch(data, "/count/more")
  end

  test "writes into lists by index, appends at the end, and removes with nil" do
    data = %{"rows" => [%{"name" => "Ana"}]}

    assert %{"rows" => [%{"name" => "Bo"}]} = Pointer.put(data, "/rows/0/name", "Bo")
    assert %{"rows" => [_ana, %{"name" => "Cy"}]} = Pointer.put(data, "/rows/1/name", "Cy")
    assert %{"rows" => []} = Pointer.put(data, "/rows/0", nil)
    assert ^data = Pointer.put(data, "/rows/5", "far")
    assert %{"count" => %{"total" => 2}} = Pointer.put(%{"count" => 1}, "/count/total", 2)
  end
end
