defmodule WardrikA2UI.ReferenceTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Reference

  test "describes each component's properties on one line, and marks the optional ones" do
    catalog = %{
      "components" => %{
        "Badge" => %{
          "allOf" => [
            %{"$ref" => "common_types.json#/$defs/Checkable"},
            %{
              "required" => ["component", "label"],
              "properties" => %{
                "component" => %{"const" => "Badge"},
                "label" => %{"$ref" => "common_types.json#/$defs/DynamicString"},
                "tone" => %{"enum" => ["calm", "loud"]},
                "shape" => %{"const" => "round"},
                "size" => %{"oneOf" => [%{"type" => "number"}, %{"$ref" => "#/Size"}]},
                "tags" => %{"type" => "array", "items" => %{"type" => "string"}},
                "parts" => %{
                  "type" => "array",
                  "items" => %{
                    "required" => ["name"],
                    "properties" => %{"name" => %{"type" => "string"}}
                  }
                },
                "value" => %{"type" => ["string", "number"]},
                "extra" => %{}
              }
            }
          ]
        }
      },
      "functions" => %{
        "now" => %{},
        "plus" => %{
          "properties" => %{
            "args" => %{"required" => ["a"], "properties" => %{"a" => %{"type" => "number"}}}
          }
        }
      }
    }

    assert [line] = Reference.describe_components(catalog)
    assert line =~ ~r/^Badge\(/
    assert line =~ "label: DynamicString"
    assert line =~ "tone?: calm|loud"
    assert line =~ ~s(shape?: "round")
    assert line =~ "size?: number or Size"
    assert line =~ "tags?: [string]"
    assert line =~ "parts?: [{name: string}]"
    assert line =~ "value?: string|number"
    assert line =~ "extra?: any"
    assert line =~ "@checks?: Checks"
    refute line =~ "component"

    assert Reference.describe_functions(catalog) == ["now()", "plus(a: number)"]
    assert Reference.describe_shared() =~ "Child is a component ID."
  end
end
