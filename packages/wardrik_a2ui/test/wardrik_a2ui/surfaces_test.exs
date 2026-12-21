defmodule WardrikA2UI.SurfacesTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Surfaces

  doctest WardrikA2UI

  @basic "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"

  setup do
    %{surfaces: Surfaces.new([Catalog.basic()])}
  end

  test "applies the spec's contact form stream, message by message", %{surfaces: surfaces} do
    messages =
      "test/fixtures/contact_form_example.jsonl"
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&JSON.decode!/1)

    [create, components, data, delete] = messages

    assert {:ok, surfaces} = Surfaces.apply(surfaces, create)
    assert {:ok, surfaces} = Surfaces.apply(surfaces, components)
    assert {:ok, surfaces} = Surfaces.apply(surfaces, data)

    assert {:ok, %Surface{data: %{"contact" => %{"firstName" => "John"}}} = surface} =
             Surfaces.fetch(surfaces, "contact_form_1")

    assert {:ok, %{"component" => "Card"}} = Surface.fetch_component(surface, "root")
    assert {:ok, surfaces} = Surfaces.apply(surfaces, delete)
    assert :error = Surfaces.fetch(surfaces, "contact_form_1")
  end

  test "keeps components across updates, replacing them by id", %{surfaces: surfaces} do
    {:ok, surfaces} =
      apply_all(surfaces, [create("card"), components("card", [text("root", "One")])])

    added = components("card", [text("note", "Two"), text("root", "Three")])
    {:ok, surfaces} = Surfaces.apply(surfaces, added)
    {:ok, surface} = Surfaces.fetch(surfaces, "card")

    assert %{"root" => %{"text" => "Three"}, "note" => %{"text" => "Two"}} = surface.components
  end

  test "refuses a whole update when one component fails its catalog", %{surfaces: surfaces} do
    {:ok, surfaces} = Surfaces.apply(surfaces, create("card"))

    bad =
      components("card", [
        text("root", "Fine"),
        %{"id" => "x", "component" => "Text", "text" => 5}
      ])

    assert {:error,
            %Error{
              code: "VALIDATION_FAILED",
              surface_id: "card",
              path: "/updateComponents/components/1/text"
            }} =
             Surfaces.apply(surfaces, bad)

    assert {:ok, %Surface{components: components}} = Surfaces.fetch(surfaces, "card")
    assert components == %{}
  end

  test "refuses a component its catalog doesn't have", %{surfaces: surfaces} do
    {:ok, surfaces} = Surfaces.apply(surfaces, create("card"))

    assert {:error,
            %Error{code: "VALIDATION_FAILED", path: "/updateComponents/components/0/component"}} =
             Surfaces.apply(
               surfaces,
               components("card", [%{"id" => "root", "component" => "Chart"}])
             )
  end

  test "refuses a surface that names a catalog the renderer doesn't draw", %{surfaces: surfaces} do
    message =
      put_in(create("card"), ["createSurface", "catalogId"], "https://example.com/other.json")

    assert {:error, %Error{code: "CATALOG_NOT_FOUND", surface_id: "card"}} =
             Surfaces.apply(surfaces, message)
  end

  test "uses the first catalog for a surface that names none", %{surfaces: surfaces} do
    message = %{"version" => "1.0", "createSurface" => %{"surfaceId" => "card"}}

    assert {:ok, surfaces} = Surfaces.apply(surfaces, message)
    assert {:ok, %Surface{catalog_id: @basic}} = Surfaces.fetch(surfaces, "card")
  end

  test "refuses creating a surface twice, and updating one that doesn't exist", %{
    surfaces: surfaces
  } do
    {:ok, surfaces} = Surfaces.apply(surfaces, create("card"))

    assert {:error, %Error{code: "INTEGRITY_ERROR"}} = Surfaces.apply(surfaces, create("card"))

    assert {:error, %Error{code: "SURFACE_NOT_FOUND", surface_id: "other"}} =
             Surfaces.apply(surfaces, components("other", [text("root", "Hi")]))
  end

  test "sets, replaces and removes data", %{surfaces: surfaces} do
    {:ok, surfaces} = Surfaces.apply(surfaces, create("card"))

    {:ok, surfaces} =
      apply_all(surfaces, [
        data("card", "/user/name", "Ana"),
        data("card", "/user/role", "Admin"),
        data("card", "/user/role", nil)
      ])

    assert {:ok, %Surface{data: %{"user" => %{"name" => "Ana"}}}} =
             Surfaces.fetch(surfaces, "card")

    {:ok, surfaces} =
      Surfaces.apply(surfaces, %{
        "version" => "1.0",
        "updateDataModel" => %{"surfaceId" => "card", "value" => %{"a" => 1}}
      })

    assert {:ok, %Surface{data: %{"a" => 1}}} = Surfaces.fetch(surfaces, "card")
  end

  test "keeps what a person enters in a surface", %{surfaces: surfaces} do
    {:ok, surfaces} = Surfaces.apply(surfaces, create("card"))
    {:ok, surface} = Surfaces.fetch(surfaces, "card")

    named = Surface.put_data(surface, "/name", "Ana")
    surfaces = Surfaces.put(surfaces, named)

    assert {:ok, %Surface{data: %{"name" => "Ana"}}} = Surfaces.fetch(surfaces, "card")
  end

  test "says a message lacks its version, before what its kind lacks", %{surfaces: surfaces} do
    message = %{"createSurface" => %{"surfaceId" => "card", "catalogId" => @basic}}

    assert {:error, %Error{surface_id: "card", path: nil, message: message}} =
             Surfaces.apply(surfaces, message)

    assert message =~ ~s("version": "1.0")
  end

  test "deleting a surface that doesn't exist does nothing", %{surfaces: surfaces} do
    message = %{"version" => "1.0", "deleteSurface" => %{"surfaceId" => "none"}}
    assert {:ok, ^surfaces} = Surfaces.apply(surfaces, message)
  end

  test "refuses a message that isn't A2UI 1.0", %{surfaces: surfaces} do
    assert {:error, %Error{code: "VALIDATION_FAILED"}} =
             Surfaces.apply(surfaces, %{
               "version" => "0.9",
               "deleteSurface" => %{"surfaceId" => "a"}
             })

    assert {:error, %Error{code: "VALIDATION_FAILED", surface_id: nil}} =
             Surfaces.apply(surfaces, %{"version" => "1.0", "deleteSurface" => %{}})

    bad_id = components("card", [%{"id" => "send-label", "component" => "Text", "text" => "Hi"}])

    assert {:error,
            %Error{
              code: "VALIDATION_FAILED",
              surface_id: "card",
              path: "/updateComponents/components/0/id"
            }} = Surfaces.apply(surfaces, bad_id)
  end

  test "refuses the function-call messages it doesn't take", %{surfaces: surfaces} do
    message = %{
      "version" => "1.0",
      "callRendererFunction" => %{
        "functionCallId" => "call_1",
        "callFunction" => %{
          "@call" => "formatNumber",
          "catalogId" => @basic,
          "args" => %{"value" => 1}
        }
      }
    }

    assert {:error, %Error{code: "NOT_SUPPORTED"}} = Surfaces.apply(surfaces, message)
  end

  test "an error becomes the message that goes back to the agent" do
    error = %Error{code: "VALIDATION_FAILED", message: "Bad.", surface_id: "card", path: "/x"}

    assert %{
             "version" => "1.0",
             "error" => %{
               "code" => "VALIDATION_FAILED",
               "message" => "Bad.",
               "surfaceId" => "card",
               "path" => "/x"
             }
           } = Error.to_message(error)
  end

  defp apply_all(surfaces, messages) do
    Enum.reduce_while(messages, {:ok, surfaces}, fn message, {:ok, surfaces} ->
      case Surfaces.apply(surfaces, message) do
        {:ok, surfaces} -> {:cont, {:ok, surfaces}}
        error -> {:halt, error}
      end
    end)
  end

  defp create(id),
    do: %{"version" => "1.0", "createSurface" => %{"surfaceId" => id, "catalogId" => @basic}}

  defp components(id, list),
    do: %{"version" => "1.0", "updateComponents" => %{"surfaceId" => id, "components" => list}}

  defp data(id, path, value),
    do: %{
      "version" => "1.0",
      "updateDataModel" => %{"surfaceId" => id, "path" => path, "value" => value}
    }

  defp text(id, text), do: %{"id" => id, "component" => "Text", "text" => text}
end
