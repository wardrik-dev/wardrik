defmodule WardrikA2UI.Catalog do
  @moduledoc """
  The components and functions a surface may use, and the schema each component is checked
  against.

    * `:id` - the `catalogId` that surfaces name it by.
    * `:components` - each component's name, mapped to its built schema.
    * `:functions` - the names of the functions it offers.
    * `:instructions` - how an agent should compose surfaces with it, written for a model.

  A renderer takes the catalogs it can draw, and a surface that names another catalog is refused
  with `"CATALOG_NOT_FOUND"`. `basic/0` is A2UI's basic catalog.
  """

  alias WardrikA2UI.Error
  alias WardrikA2UI.Schemas

  @enforce_keys [:id, :components, :functions, :instructions]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          id: String.t(),
          components: %{String.t() => JSV.Root.t()},
          functions: MapSet.t(String.t()),
          instructions: String.t()
        }

  @basic "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
  @common "https://a2ui.org/specification/v1_0/common_types.json"
  @resolver [Schemas, JSV.Resolver.Embedded]

  @basic_catalog @basic
                 |> Schemas.fetch!()
                 |> then(fn catalog ->
                   components =
                     Map.new(catalog["components"], fn {name, _schema} ->
                       schema = %{
                         "$schema" => "https://json-schema.org/draft/2020-12/schema",
                         "allOf" => [
                           %{"$ref" => @common <> "#/$defs/ComponentCommon"},
                           %{"$ref" => @basic <> "#/components/" <> name}
                         ]
                       }

                       {name, JSV.build!(schema, resolver: @resolver)}
                     end)

                   %{
                     components: components,
                     functions:
                       catalog["functions"]
                       |> Map.keys()
                       |> MapSet.new(),
                     instructions: catalog["instructions"]
                   }
                 end)

  @doc "Returns A2UI's basic catalog: 18 components, such as `Text` and `Button`, and 14 functions."
  @spec basic() :: t()
  def basic do
    %__MODULE__{
      id: @basic,
      components: @basic_catalog.components,
      functions: @basic_catalog.functions,
      instructions: @basic_catalog.instructions
    }
  end

  @doc """
  Checks `component` against the catalog's schema for its type.

  The error's `:path` points into the component, as `/text`. A surface puts the component's place
  in its message in front.
  """
  @spec check(t(), map()) :: :ok | {:error, Error.t()}
  def check(%__MODULE__{} = catalog, %{"component" => name} = component) do
    case Map.fetch(catalog.components, name) do
      {:ok, root} -> validate(root, component)
      :error -> {:error, refuse("/component", "#{catalog.id} has no component #{name}.")}
    end
  end

  def check(%__MODULE__{}, _component),
    do: {:error, refuse("/component", "A component needs a component type.")}

  defp validate(root, component) do
    case JSV.validate(component, root) do
      {:ok, _component} -> :ok
      {:error, error} -> {:error, Error.describe(error)}
    end
  end

  defp refuse(path, message), do: %Error{code: "VALIDATION_FAILED", message: message, path: path}
end
