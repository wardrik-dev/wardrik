defmodule WardrikWeb.Chart do
  @moduledoc """
  Draws a `Chart` from Wardrik's A2UI catalog on the server, so it needs no JavaScript and stays in
  place when the page renders again.

  The chart has one time axis and one value axis that includes zero. The plot stretches to the
  width it is given, while its lines and labels keep their size. Each series takes the next of
  eight colors, in a fixed order, so a series keeps its color while points stream in. A legend
  names the series when there are two or more. Hovering a time shows every series' value at that
  time. A table of every point sits under the chart, for people who can't tell the colors apart
  and for screen readers.
  """

  use Phoenix.Component

  alias Phoenix.LiveView.JS
  alias WardrikA2UI.Functions
  alias WardrikA2UI.Series

  @size 1000

  @doc "Draws `series` as a chart."
  attr :id, :string, required: true
  attr :title, :string, default: nil
  attr :variant, :string, default: "line"
  attr :unit, :string, default: nil
  attr :series, :list, required: true, doc: "The chart's `WardrikA2UI.Series`."
  attr :label, :string, default: nil, doc: "The chart's accessible name, if not its title."
  attr :style, :string, default: nil

  attr :least, :integer,
    default: 0,
    doc: "The lowest value that the top of the chart stands for, however small the values are."

  @spec chart(map()) :: Phoenix.LiveView.Rendered.t()
  def chart(assigns) do
    assigns = assign(assigns, :plot, plan(assigns.series, assigns.variant, assigns.least))

    ~H"""
    <figure id={@id} class="a2ui-chart" style={@style}>
      <figcaption :if={@title} class="a2ui-chart-title">{@title}</figcaption>
      <ul :if={length(@series) > 1} class="a2ui-legend">
        <li :for={{series, index} <- Enum.with_index(@series)} :key={index} class={"s#{index}"}>
          <i class="swatch" aria-hidden="true"></i>{series.label}
        </li>
      </ul>
      <div class="a2ui-frame">
        <div class="a2ui-y" aria-hidden="true">
          <span :for={{value, y} <- @plot.y_ticks} :key={value} style={"top: #{y / 10}%"}>
            {Series.write_value(value, nil)}
          </span>
        </div>
        <div class="a2ui-stage">
          <svg
            viewBox={"0 0 #{@plot.size} #{@plot.size}"}
            preserveAspectRatio="none"
            role="img"
            aria-label={@label || @title || "Chart"}
            class={"a2ui-plot #{@variant}"}
          >
            <line
              :for={{value, y} <- @plot.y_ticks}
              :key={value}
              class={["rule", value == 0 && "zero"]}
              x1="0"
              x2={@plot.size}
              y1={y}
              y2={y}
            />
            <g :for={{series, index} <- Enum.with_index(@series)} :key={index} class={"s#{index}"}>
              <path :if={@variant == "area"} class="fill" d={draw_area(@plot, series.points)} />
              <path :if={@variant != "bar"} class="line" d={draw_line(@plot, series.points)} />
              <rect
                :for={bar <- list_bars(@plot, series.points, index, length(@series))}
                :if={@variant == "bar"}
                class="bar"
                x={bar.x}
                y={bar.y}
                width={bar.width}
                height={bar.height}
              />
            </g>
            <rect
              :for={band <- list_bands(@plot)}
              :key={band.at}
              class="band"
              x={band.x}
              y="0"
              width={band.width}
              height={@plot.size}
            >
              <title>{describe_band(band.at, @series, @unit)}</title>
            </rect>
          </svg>
          <p :if={@plot.empty} class="a2ui-none">No data yet.</p>
          <div class="a2ui-x" aria-hidden="true">
            <span :for={{at, x} <- @plot.x_ticks} :key={at} style={"left: #{x / 10}%"}>
              {write_time(at, @plot.span)}
            </span>
          </div>
        </div>
      </div>
      <details
        :if={!@plot.empty}
        id={@id <> "-data"}
        class="a2ui-chart-data"
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary>Data</summary>
        <table class="list">
          <thead>
            <tr>
              <th>Series</th><th>Time</th><th>Value</th>
            </tr>
          </thead>
          <tbody>
            <%= for series <- @series, {at, value} <- series.points do %>
              <tr>
                <td>{series.label}</td>
                <td>{write_time(at, 0)}</td>
                <td>{Series.write_value(value, @unit)}</td>
              </tr>
            <% end %>
          </tbody>
        </table>
      </details>
    </figure>
    """
  end

  defp plan(series, variant, least) do
    points = Enum.flat_map(series, & &1.points)

    times =
      points
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.sort()

    {low, high, step} =
      points
      |> Enum.map(&elem(&1, 1))
      |> choose_values(least)

    {first, last} = choose_times(times, variant)

    plot = %{
      size: @size,
      first: first,
      last: last,
      low: low,
      high: high,
      span: last - first,
      times: times,
      empty: times == []
    }

    y_ticks =
      low
      |> Stream.iterate(&(&1 + step))
      |> Enum.take_while(&(&1 <= high + step / 1000))
      |> Enum.map(&{tidy(&1), place_y(plot, &1)})

    x_ticks =
      0..4
      |> Enum.map(&(first + div((last - first) * &1, 4)))
      |> Enum.uniq()
      |> Enum.map(&{&1, place_x(plot, &1)})

    Map.merge(plot, %{y_ticks: y_ticks, x_ticks: list_x_ticks(times, x_ticks)})
  end

  defp list_x_ticks([], _ticks), do: []
  defp list_x_ticks(_times, ticks), do: ticks

  defp choose_values([], _least), do: {0, 1, 0.25}

  defp choose_values(values, least) do
    {min, max} = Enum.min_max(values)
    low = min(min, 0)
    high = max(max, least)
    step = round_step((high - low) / 4)
    floor = :math.floor(low / step) * step
    ceiling = :math.ceil(high / step) * step
    {tidy(floor), tidy(raise_top(floor, ceiling, step)), step}
  end

  defp raise_top(floor, ceiling, step) when ceiling <= floor, do: floor + step
  defp raise_top(_floor, ceiling, _step), do: ceiling

  defp round_step(raw) when raw <= 0, do: 1

  defp round_step(raw) do
    scale = :math.pow(10, :math.floor(:math.log10(raw)))
    fraction = raw / scale

    cond do
      fraction <= 1 -> scale
      fraction <= 2 -> 2 * scale
      fraction <= 5 -> 5 * scale
      true -> 10 * scale
    end
  end

  defp tidy(value) when is_float(value) do
    rounded = Float.round(value, 6)
    whole = trunc(rounded)
    if whole == rounded, do: whole, else: rounded
  end

  defp tidy(value), do: value

  defp choose_times([], _variant), do: {0, 1}

  defp choose_times(times, variant) do
    pad = pad_times(times, variant)
    {List.first(times) - pad, List.last(times) + pad}
  end

  defp pad_times([_one], _variant), do: :timer.hours(1)

  defp pad_times(times, "bar") do
    gap =
      times
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] -> b - a end)
      |> Enum.min()

    div(gap, 2)
  end

  defp pad_times(_times, _variant), do: 0

  defp place_x(plot, at) do
    share = (at - plot.first) / max(plot.last - plot.first, 1)
    Float.round(share * plot.size, 2)
  end

  defp place_y(plot, value) do
    share = (value - plot.low) / max(plot.high - plot.low, 1.0e-9)
    Float.round(plot.size - share * plot.size, 2)
  end

  defp draw_line(_plot, []), do: nil

  defp draw_line(plot, points) do
    points
    |> Enum.map_join(" L", fn {at, value} -> "#{place_x(plot, at)},#{place_y(plot, value)}" end)
    |> then(&("M" <> &1))
  end

  defp draw_area(_plot, []), do: nil

  defp draw_area(plot, [{first, _value} | _rest] = points) do
    {last, _value} = List.last(points)
    zero = place_y(plot, 0)

    draw_line(plot, points) <>
      " L#{place_x(plot, last)},#{zero} L#{place_x(plot, first)},#{zero} Z"
  end

  defp list_bars(plot, points, index, count) do
    zero = place_y(plot, 0)
    group = plot.size / max(length(plot.times), 1) * 0.8
    width = group / count

    Enum.map(points, fn {at, value} ->
      y = place_y(plot, value)

      %{
        x: Float.round(place_x(plot, at) - group / 2 + index * width, 2),
        y: min(y, zero),
        width: Float.round(width, 2),
        height: Float.round(abs(zero - y), 2)
      }
    end)
  end

  defp list_bands(plot) do
    middles =
      plot.times
      |> Enum.map(&place_x(plot, &1))
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] -> Float.round((a + b) / 2, 2) end)

    Enum.zip_with([plot.times, [0.0 | middles], middles ++ [plot.size / 1]], fn [at, from, to] ->
      %{at: at, x: from, width: Float.round(to - from, 2)}
    end)
  end

  defp describe_band(at, series, unit) do
    values =
      series
      |> Enum.flat_map(fn %Series{label: label, points: points} ->
        points
        |> List.keyfind(at, 0)
        |> describe_value(label, unit)
      end)
      |> Enum.join(", ")

    "#{write_time(at, 0)}: #{values}"
  end

  defp describe_value(nil, _label, _unit), do: []

  defp describe_value({_at, value}, label, unit),
    do: ["#{label} #{Series.write_value(value, unit)}"]

  defp write_time(at, span) do
    {:ok, text} = Functions.call("formatDate", %{"value" => at, "format" => choose_format(span)})
    text
  end

  defp choose_format(0), do: "MMM d, yyyy HH:mm"
  defp choose_format(span) when span <= 600_000, do: "HH:mm:ss"
  defp choose_format(span) when span <= 129_600_000, do: "HH:mm"
  defp choose_format(span) when span <= 10_368_000_000, do: "MMM d"
  defp choose_format(_span), do: "MMM yyyy"
end
