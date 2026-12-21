defmodule WardrikA2UI.KeyValue do
  @moduledoc """
  A `KeyValue` from Wardrik's catalog, read in its scope: its title, and each item's label and
  value as text.
  """

  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Expression
  alias WardrikA2UI.Scope

  @enforce_keys [:title, :items]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{title: String.t(), items: [{String.t(), String.t()}]}

  @doc """
  Reads the `KeyValue` component `key_value` in `scope`.

      iex> surface = %WardrikA2UI.Surface{id: "s", catalog_id: "c", catalogs: %{}, components: %{}, data: %{"status" => "shipped"}, send_data_model: false}
      iex> scope = WardrikA2UI.Scope.root(surface)
      iex> WardrikA2UI.KeyValue.read(scope, %{"items" => [%{"label" => "Status", "value" => %{"@path" => "/status"}}]})
      %WardrikA2UI.KeyValue{title: "", items: [{"Status", "shipped"}]}
  """
  @spec read(Scope.t(), map()) :: t()
  def read(%Scope{} = scope, %{"items" => items} = key_value) do
    %__MODULE__{
      title: read_text(scope, key_value["title"]),
      items: Enum.map(items, &{read_text(scope, &1["label"]), read_text(scope, &1["value"])})
    }
  end

  @doc "Describes the values in plain text: the title, then a `label: value` line per item."
  @spec summarize(t()) :: [String.t()]
  def summarize(%__MODULE__{title: title, items: items}) do
    lines = Enum.map(items, fn {label, value} -> "#{label}: #{value}" end)
    Enum.reject([title | lines], &(&1 == ""))
  end

  defp read_text(_scope, nil), do: ""

  defp read_text(scope, value) do
    scope
    |> Expression.read(value)
    |> Conversion.to_text()
  end
end
