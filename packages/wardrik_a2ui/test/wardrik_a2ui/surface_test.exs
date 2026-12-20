defmodule WardrikA2UI.SurfaceTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Action
  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Surface

  @at ~U[2026-12-20 10:15:30Z]

  test "lists static children, and repeats a template for each item" do
    surface =
      build(
        [
          %{"id" => "root", "component" => "Column", "children" => ["title", "people"]},
          %{"id" => "title", "component" => "Text", "text" => "Team"},
          %{
            "id" => "people",
            "component" => "List",
            "children" => %{"componentId" => "row", "path" => "/people"}
          },
          %{"id" => "row", "component" => "Text", "text" => %{"@path" => "name"}}
        ],
        %{"people" => [%{"name" => "Ana"}, %{"name" => "Bo"}]}
      )

    root = Scope.root(surface)

    assert [{"title", _title}, {"people", people}] = Surface.children(root, ["title", "people"])

    assert [
             {"row", %Scope{path: "/people/0", indexes: [0]}},
             {"row", %Scope{path: "/people/1", indexes: [1]}}
           ] =
             Surface.children(people, %{"componentId" => "row", "path" => "/people"})

    assert [] = Surface.children(root, %{"componentId" => "row", "path" => "/nobody"})
    assert "Team\nAna\nBo" = Surface.text(surface)
  end

  test "stops at a depth of 50, so a list that refers back to itself ends" do
    surface = build([%{"id" => "root", "component" => "Column", "children" => ["root"]}], %{})

    deepest =
      Enum.reduce(1..50, Scope.root(surface), fn _level, scope -> Scope.nest(scope) end)

    assert [] = Surface.children(deepest, ["root"])
    assert "" = Surface.text(surface)
  end

  test "writes what a person enters, so the components that read it show it" do
    surface =
      build(
        [
          %{
            "id" => "root",
            "component" => "Text",
            "text" => %{"@call" => "formatString", "args" => %{"value" => "Hi ${/form/name}"}}
          }
        ],
        %{}
      )

    surface = Surface.put_data(surface, "/form/name", "Ana")
    assert "Hi Ana" = Surface.text(surface)
  end

  test "builds the action a click sends, with what the person entered" do
    button = %{
      "id" => "send",
      "component" => "Button",
      "child" => "label",
      "action" => %{
        "event" => %{
          "name" => "submit",
          "userMessage" => %{
            "@call" => "formatString",
            "args" => %{"value" => "Sent ${/form/email}"}
          },
          "context" => %{"email" => %{"@path" => "/form/email"}, "source" => "card"}
        }
      },
      "@checks" => [
        %{
          "condition" => %{
            "@call" => "email",
            "args" => %{"value" => %{"@path" => "/form/email"}}
          }
        }
      ]
    }

    surface = build([button], %{"form" => %{"email" => "nope"}})
    scope = Scope.root(surface)

    assert {:error, %Error{message: "Enter a valid email address."}} =
             Action.build(scope, button, at: @at)

    scope =
      surface
      |> Surface.put_data("/form/email", "ana@acme.test")
      |> Scope.root()

    assert {:ok,
            %{
              "version" => "1.0",
              "action" => %{
                "name" => "submit",
                "surfaceId" => "card",
                "sourceComponentId" => "send",
                "timestamp" => "2026-12-20T10:15:30Z",
                "userMessage" => "Sent ana@acme.test",
                "context" => %{"email" => "ana@acme.test", "source" => "card"}
              }
            }} = Action.build(scope, button, at: @at)
  end

  test "sends nothing for a component without an event" do
    link = %{
      "id" => "open",
      "component" => "Button",
      "child" => "label",
      "action" => %{
        "functionCall" => %{"@call" => "openUrl", "args" => %{"url" => "https://a.test"}}
      }
    }

    surface = build([link], %{})

    assert {:error, %Error{message: "The component open has no event to send."}} =
             surface
             |> Scope.root()
             |> Action.build(link, at: @at)
  end

  defp build(components, data) do
    {:ok, surface} =
      Surface.create(%{"surfaceId" => "card", "dataModel" => data, "components" => components}, [
        Catalog.basic()
      ])

    surface
  end
end
