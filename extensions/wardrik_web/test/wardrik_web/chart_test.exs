defmodule WardrikWeb.ChartTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias WardrikA2UI.Series
  alias WardrikWeb.Chart

  test "draws a series with one point" do
    assert draw([{0, 12}]) =~ "Load 12 %"
  end

  test "labels each time once when the points are milliseconds apart" do
    html = draw([{0, 1}, {2, 3}])
    assert [_before, _first, _second, _third] = String.split(html, ~s(<span style="left:))
  end

  test "writes seconds on the time axis of a few minutes" do
    assert draw([{0, 1}, {300_000, 3}]) =~ "00:01:15"
  end

  test "keeps the top of the chart at least as high as asked" do
    assert draw([{0, 1}, {1000, 1}], 100) =~ ~r/>\s*100\s*</
  end

  defp draw(points, least \\ 0) do
    render_component(&Chart.chart/1,
      id: "load",
      unit: "%",
      least: least,
      series: [%Series{label: "Load", points: points}]
    )
  end
end
