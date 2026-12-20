defmodule WardrikA2UI.Series do
  @moduledoc """
  A series of a `Chart` from Wardrik's catalog, read in the chart's scope: its label, and its
  points as `{time, value}`, oldest first, where `time` is a Unix time in milliseconds.

  A point whose time or value can't be read is left out, so a chart draws what it can while its
  data streams in.
  """

  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Expression
  alias WardrikA2UI.Scope

  @enforce_keys [:label, :points]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{label: String.t(), points: [{integer(), number()}]}

  @doc """
  Reads the series of the `Chart` component `chart` in `scope`.

      iex> surface = %WardrikA2UI.Surface{id: "s", catalog_id: "c", catalogs: %{}, components: %{}, data: %{"p" => [%{"t" => 0, "v" => 2}]}, send_data_model: false}
      iex> scope = WardrikA2UI.Scope.root(surface)
      iex> WardrikA2UI.Series.read(scope, %{"series" => [%{"label" => "p95", "points" => %{"@path" => "/p"}}]})
      [%WardrikA2UI.Series{label: "p95", points: [{0, 2}]}]
  """
  @spec read(Scope.t(), map()) :: [t()]
  def read(%Scope{} = scope, %{"series" => series}), do: Enum.map(series, &read_one(scope, &1))

  defp read_one(scope, %{"label" => label, "points" => points}) do
    name =
      scope
      |> Expression.read(label)
      |> Conversion.to_text()

    read =
      scope
      |> Expression.read(points)
      |> list_points()

    %__MODULE__{label: name, points: read}
  end

  defp list_points(points) when is_list(points) do
    points
    |> Enum.flat_map(&read_point/1)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp list_points(_points), do: []

  defp read_point(%{"t" => time, "v" => value}) do
    case {read_time(time), Conversion.to_number(value)} do
      {{:ok, at}, number} when is_number(number) -> [{at, number}]
      _unreadable -> []
    end
  end

  defp read_point(_point), do: []

  @doc """
  Reads a point's time as a Unix time in milliseconds: an ISO 8601 date, or date and time, or a
  number of milliseconds. A time without an offset is UTC.

      iex> WardrikA2UI.Series.read_time("2026-12-20T10:00:00Z")
      {:ok, 1_797_760_800_000}

      iex> WardrikA2UI.Series.read_time("soon")
      :error
  """
  @spec read_time(term()) :: {:ok, integer()} | :error
  def read_time(time) when is_number(time), do: {:ok, trunc(time)}

  def read_time(time) when is_binary(time) do
    with :error <- read_datetime(time),
         :error <- read_naive(time),
         do: read_day(time)
  end

  def read_time(_time), do: :error

  defp read_datetime(time) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> {:ok, DateTime.to_unix(at, :millisecond)}
      {:error, _reason} -> :error
    end
  end

  defp read_naive(time) do
    case NaiveDateTime.from_iso8601(time) do
      {:ok, at} -> {:ok, to_unix(at)}
      {:error, _reason} -> :error
    end
  end

  defp read_day(time) do
    case Date.from_iso8601(time) do
      {:ok, day} -> {:ok, to_unix_day(day)}
      {:error, _reason} -> :error
    end
  end

  defp to_unix_day(day) do
    day
    |> NaiveDateTime.new!(~T[00:00:00])
    |> to_unix()
  end

  defp to_unix(naive) do
    naive
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.to_unix(:millisecond)
  end

  @doc """
  Writes `value` with `unit` after it: whole numbers as they are, others with at most two
  decimals.

      iex> WardrikA2UI.Series.write_value(120, "ms")
      "120 ms"

      iex> WardrikA2UI.Series.write_value(0.125, nil)
      "0.13"
  """
  @spec write_value(number(), String.t() | nil) :: String.t()
  def write_value(value, nil), do: write_number(value)
  def write_value(value, unit), do: write_number(value) <> " " <> unit

  defp write_number(value) when is_integer(value), do: Integer.to_string(value)

  defp write_number(value) do
    whole = trunc(value)

    if whole == value,
      do: Integer.to_string(whole),
      else: :erlang.float_to_binary(value, [:compact, decimals: 2])
  end

  @doc """
  Says what a series holds in one line, for places that can't draw a chart.

      iex> WardrikA2UI.Series.summarize(%WardrikA2UI.Series{label: "p95", points: [{0, 80}, {1, 120}]}, "ms")
      "p95: 120 ms now, from 80 ms to 120 ms over 2 points"

      iex> WardrikA2UI.Series.summarize(%WardrikA2UI.Series{label: "p95", points: []}, "ms")
      "p95: no points yet"
  """
  @spec summarize(t(), String.t() | nil) :: String.t()
  def summarize(%__MODULE__{label: label, points: []}, _unit), do: "#{label}: no points yet"

  def summarize(%__MODULE__{label: label, points: points}, unit) do
    values = Enum.map(points, &elem(&1, 1))
    {_at, latest} = List.last(points)
    {low, high} = Enum.min_max(values)

    "#{label}: #{write_value(latest, unit)} now, from #{write_value(low, unit)} to " <>
      "#{write_value(high, unit)} over #{length(points)} #{pluralize_point(points)}"
  end

  defp pluralize_point([_one]), do: "point"
  defp pluralize_point(_points), do: "points"
end
