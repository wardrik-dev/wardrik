defmodule WardrikA2UI.TableTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Surfaces

  doctest WardrikA2UI.Table
  doctest WardrikA2UI.KeyValue

  @wardrik "https://wardrik.tech/a2ui/v1/catalog.json"

  @table %{
    "id" => "orders",
    "component" => "Table",
    "title" => "Open orders",
    "columns" => [
      %{"key" => "id", "label" => "Order"},
      %{"key" => "total", "label" => "Total", "align" => "end"}
    ],
    "rows" => %{"@path" => "/orders"}
  }

  @facts %{
    "id" => "facts",
    "component" => "KeyValue",
    "title" => "Order A-1",
    "items" => [
      %{"label" => "Status", "value" => %{"@path" => "/status"}},
      %{"label" => "Owner", "value" => "Ana"}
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
          %{"id" => "root", "component" => "Column", "children" => ["facts", "orders"]},
          @facts,
          @table
        ]
      }
    }

    {:ok, surfaces} = Surfaces.apply(surfaces, create)
    {:ok, surfaces} = Surfaces.apply(surfaces, components)
    {:ok, surface} = Surfaces.fetch(surfaces, "s")
    surface
  end

  test "Wardrik's catalog takes Table and KeyValue, and the basic catalog doesn't" do
    catalog = Catalog.wardrik()

    assert :ok = Catalog.check(catalog, @table)
    assert :ok = Catalog.check(catalog, @facts)
    assert {:error, %Error{}} = Catalog.check(Catalog.basic(), @table)

    unkeyed = Map.put(@table, "columns", [%{"label" => "Order"}])
    assert {:error, %Error{path: "/columns/0"}} = Catalog.check(catalog, unkeyed)
    assert catalog.instructions =~ "Use Table for records"
    assert catalog.reference =~ "\nTable(columns: [TableColumn]"
    assert catalog.reference =~ "\nKeyValue(items: [{label: DynamicString, value: DynamicString}]"
    refute catalog.reference =~ "[Column]"
  end

  test "says what a table and its labeled values hold in the surface's text" do
    surface =
      open(%{
        "status" => "shipped",
        "orders" => [%{"id" => "A-1", "total" => 12}, "not a row", %{"id" => "A-2"}]
      })

    assert Surface.text(surface) ==
             "Order A-1\nStatus: shipped\nOwner: Ana\nOpen orders\nOrder | Total\nA-1 | 12\nA-2 | "
  end

  test "reads a missing binding as no rows" do
    surface = open(%{})
    assert Surface.text(surface) == "Order A-1\nStatus: \nOwner: Ana\nOpen orders\nOrder | Total"
  end
end
