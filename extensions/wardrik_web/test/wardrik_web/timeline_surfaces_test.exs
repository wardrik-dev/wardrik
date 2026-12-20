defmodule WardrikWeb.Timeline.SurfacesTest do
  use ExUnit.Case, async: true

  alias WardrikWeb.Timeline.Surfaces

  defp create(id),
    do: %{"version" => "1.0", "createSurface" => %{"surfaceId" => id, "catalogId" => "c"}}

  defp change(id, value),
    do: %{
      "version" => "1.0",
      "updateDataModel" => %{"surfaceId" => id, "path" => "/v", "value" => value}
    }

  defp show(messages, status \\ "ok"),
    do: %{
      "type" => "tool",
      "status" => status,
      "arguments" => %{"messages" => messages},
      "result" => %{"surfaces" => []}
    }

  defp run(id, steps), do: %{"id" => id, "kind" => "run", "steps" => steps}

  test "draws a surface at the step that created it, with every message about it so far" do
    first = run("r1", [%{"type" => "text"}, show([create("a"), change("a", 1)])])
    {surfaces, [marked], []} = Surfaces.put_items(Surfaces.new(), [first], order: ["r1"])

    assert %{"steps" => [%{"type" => "text"} = text, %{"drawn" => [drawn], "changed" => []}]} =
             marked

    refute Map.has_key?(text, "drawn")
    assert drawn == %{"id" => "item-r1-step-1-a", "messages" => [create("a"), change("a", 1)]}

    second = run("r2", [show([change("a", 2), change("b", 1)])])
    {surfaces, [marked], updates} = Surfaces.put_items(surfaces, [second], order: ["r1", "r2"])

    assert %{"steps" => [%{"drawn" => [], "changed" => ["a", "b"]}]} = marked
    assert [{"item-r1-step-1-a", [_create, _first, changed]}] = updates
    assert changed == change("a", 2)

    {_surfaces, [again], []} = Surfaces.put_items(surfaces, [first], order: ["r1", "r2"])
    assert %{"steps" => [_text, %{"drawn" => [%{"messages" => [_, _, _]}]}]} = again
  end

  test "starts a new surface where one with the same ID is created again" do
    items = [run("r1", [show([create("a")])]), run("r2", [show([create("a"), change("a", 1)])])]

    {_surfaces, [first, second], []} =
      Surfaces.put_items(Surfaces.new(), items, order: ["r1", "r2"])

    assert %{"steps" => [%{"drawn" => [%{"messages" => [_create]}]}]} = first

    assert %{"steps" => [%{"drawn" => [%{"id" => "item-r2-step-0-a", "messages" => [_, _]}]}]} =
             second
  end

  test "leaves out calls that failed, and forgets an item's calls when it has none" do
    failed = run("r1", [show([create("a")], "error")])
    {surfaces, [marked], []} = Surfaces.put_items(Surfaces.new(), [failed], order: ["r1"])
    assert marked == failed
    assert surfaces.shown == %{}

    {surfaces, _marked, []} =
      Surfaces.put_items(surfaces, [run("r1", [show([create("a")])])], order: ["r1"])

    assert Map.has_key?(surfaces.shown, "r1")
    {surfaces, _marked, []} = Surfaces.put_items(surfaces, [run("r1", [])], order: ["r1"])
    assert surfaces.shown == %{}

    user = %{"id" => "m1", "kind" => "user", "text" => "Hi"}
    assert {_surfaces, [^user], []} = Surfaces.put_items(surfaces, [user], order: ["m1"])
  end
end
