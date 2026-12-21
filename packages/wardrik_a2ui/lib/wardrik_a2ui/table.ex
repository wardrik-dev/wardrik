defmodule WardrikA2UI.Table do
  @moduledoc """
  A `Table` from Wardrik's catalog, read in the table's scope: its title, its columns, and its
  rows as the text of each cell, in the columns' order.

  A row that isn't an object is left out, and a field a row doesn't have is empty, so a table
  draws what it can while its data streams in.
  """

  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Expression
  alias WardrikA2UI.Scope

  @enforce_keys [:title, :columns, :rows]
  defstruct @enforce_keys

  @typedoc "A column's heading, and whether its values sit at the `:start` or the `:end`."
  @type column() :: %{label: String.t(), align: :start | :end}

  @type t() :: %__MODULE__{title: String.t(), columns: [column()], rows: [[String.t()]]}

  @doc """
  Reads the `Table` component `table` in `scope`.

      iex> surface = %WardrikA2UI.Surface{id: "s", catalog_id: "c", catalogs: %{}, components: %{}, data: %{"orders" => [%{"id" => "A-1", "total" => 12}]}, send_data_model: false}
      iex> scope = WardrikA2UI.Scope.root(surface)
      iex> WardrikA2UI.Table.read(scope, %{"columns" => [%{"key" => "id", "label" => "Order"}, %{"key" => "total", "label" => "Total", "align" => "end"}], "rows" => %{"@path" => "/orders"}})
      %WardrikA2UI.Table{title: "", columns: [%{label: "Order", align: :start}, %{label: "Total", align: :end}], rows: [["A-1", "12"]]}
  """
  @spec read(Scope.t(), map()) :: t()
  def read(%Scope{} = scope, %{"columns" => columns} = table) do
    keys = Enum.map(columns, & &1["key"])

    rows =
      scope
      |> Expression.read(table["rows"])
      |> list_rows(keys)

    %__MODULE__{
      title: read_text(scope, table["title"]),
      columns: Enum.map(columns, &read_column(scope, &1)),
      rows: rows
    }
  end

  @doc """
  Describes the table in plain text: its title, a line of headings, and a line per row, with the
  cells apart by ` | `.
  """
  @spec summarize(t()) :: [String.t()]
  def summarize(%__MODULE__{title: title, columns: columns, rows: rows}) do
    headings = Enum.map_join(columns, " | ", & &1.label)
    lines = Enum.map(rows, &Enum.join(&1, " | "))
    Enum.reject([title, headings | lines], &(&1 == ""))
  end

  defp read_column(scope, column) do
    %{label: read_text(scope, column["label"]), align: read_align(column["align"])}
  end

  defp read_align("end"), do: :end
  defp read_align(_align), do: :start

  defp list_rows(rows, keys) when is_list(rows) do
    for %{} = row <- rows, do: Enum.map(keys, &read_cell(row, &1))
  end

  defp list_rows(_rows, _keys), do: []

  defp read_cell(row, key) do
    row
    |> Map.get(key)
    |> Conversion.to_text()
  end

  defp read_text(_scope, nil), do: ""

  defp read_text(scope, value) do
    scope
    |> Expression.read(value)
    |> Conversion.to_text()
  end
end
