defmodule WardrikA2UI.SeriesTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Series
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Surfaces

  doctest WardrikA2UI.Series

  @wardrik "https://wardrik.tech/a2ui/v1/catalog.json"

  @chart %{
    "id" => "latency",
    "component" => "Chart",
    "title" => "Latency",
    "unit" => "ms",
    "series" => [
      %{"label" => "p50", "points" => %{"@path" => "/p50"}},
      %{"label" => "p95", "points" => [%{"t" => "2026-12-20T10:00:00Z", "v" => 300}]}
    ]
  }

  defp open(data) do
    surfaces = Surfaces.new([Catalog.wardrik(), Catalog.basic()])

    create = %{
      "version" => "1.0",
      "createSurface" => %{"surfaceId" => "s", "catalogId" => @wardrik, "dataModel" => data}
    }

    components = %{
      "version" => "1.0",
      "updateComponents" => %{
        "surfaceId" => "s",
        "components" => [
          %{"id" => "root", "component" => "Column", "children" => ["latency", "note"]},
          @chart,
          %{"id" => "note", "component" => "Text", "text" => "Last hour."}
        ]
      }
    }

    {:ok, surfaces} = Surfaces.apply(surfaces, create)
    {:ok, surfaces} = Surfaces.apply(surfaces, components)
    {:ok, surface} = Surfaces.fetch(surfaces, "s")
    surface
  end

  test "Wardrik's catalog takes the basic components and Chart together" do
    catalog = Catalog.wardrik()

    assert :ok = Catalog.check(catalog, %{"id" => "t", "component" => "Text", "text" => "Hi"})
    assert :ok = Catalog.check(catalog, @chart)
    assert {:error, %Error{}} = Catalog.check(Catalog.basic(), @chart)

    too_many = Map.put(@chart, "series", List.duplicate(%{"label" => "x", "points" => []}, 9))
    assert {:error, %Error{path: "/series"}} = Catalog.check(catalog, too_many)
    assert catalog.instructions =~ "Use Chart for values over time"

    assert catalog.reference =~
             "\nChart(series: [{label: DynamicString, points: DataBinding or [Point]}]"

    assert catalog.reference =~ "\nTextField(label: DynamicString, placeholder?: DynamicString"
    assert catalog.reference =~ "\nformatDate(format: DynamicString, value: DynamicValue)"
    refute Catalog.basic().reference =~ "Chart("
  end

  test "reads each series in time order, leaving out points it can't read" do
    surface =
      open(%{
        "p50" => [
          %{"t" => "2026-12-20T10:05:00", "v" => "90"},
          %{"t" => "2026-12-20", "v" => 70},
          %{"t" => 1_797_760_800_000, "v" => 80.5},
          %{"t" => "later", "v" => 1},
          %{"t" => 0, "v" => "many"},
          "not a point"
        ]
      })

    {:ok, chart} = Surface.fetch_component(surface, "latency")

    assert [
             %Series{
               label: "p50",
               points: [
                 {1_797_724_800_000, 70},
                 {1_797_760_800_000, 80.5},
                 {1_797_761_100_000, 90}
               ]
             },
             %Series{label: "p95", points: [{1_797_760_800_000, 300}]}
           ] = read_series(surface, chart)
  end

  test "says what a chart holds in the surface's text" do
    surface = open(%{})

    assert Surface.text(surface) ==
             "Latency\np50: no points yet\np95: 300 ms now, from 300 ms to 300 ms over 1 point\nLast hour."
  end

  test "reads a missing or wrong-shaped binding as no points" do
    surface = open(%{"p50" => %{"t" => 0}})
    {:ok, chart} = Surface.fetch_component(surface, "latency")

    assert [%Series{points: []}, _p95] = read_series(surface, chart)
    assert :error = Series.read_time(%{})
    assert "2.5 ms" = Series.write_value(2.5, "ms")
    assert "3" = Series.write_value(3.0, nil)
  end

  defp read_series(surface, chart) do
    surface
    |> Scope.root()
    |> Series.read(chart)
  end
end
