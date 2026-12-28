defmodule WardrikA2UI.Catalog do
  @moduledoc """
  The components and functions a surface may use, and the schema each component is checked
  against.

    * `:id` - the `catalogId` that surfaces name it by.
    * `:components` - each component's name, mapped to its built schema.
    * `:functions` - the names of the functions it offers.
    * `:instructions` - how an agent should compose surfaces with it, written for a model.
    * `:reference` - each component's properties and each function's arguments, one per line,
      and what the shared types take, written for a model.

  A renderer takes the catalogs it can draw, and a surface that names another catalog is refused
  with `"CATALOG_NOT_FOUND"`. `basic/0` is A2UI's basic catalog, and `wardrik/0` adds
  `Chart`, `Table` and `KeyValue` to it.
  """

  alias WardrikA2UI.Error
  alias WardrikA2UI.Schemas

  @enforce_keys [:id, :components, :functions, :instructions, :reference]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          id: String.t(),
          components: %{String.t() => JSV.Root.t()},
          functions: MapSet.t(String.t()),
          instructions: String.t(),
          reference: String.t()
        }

  @basic "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
  @wardrik "https://wardrik.tech/a2ui/v1/catalog.json"
  @common "https://a2ui.org/specification/v1_0/common_types.json"
  @resolver [Schemas, JSV.Resolver.Embedded]

  build = fn id ->
    catalog = Schemas.fetch!(id)

    components =
      Map.new(catalog["components"], fn {name, _schema} ->
        schema = %{
          "$schema" => "https://json-schema.org/draft/2020-12/schema",
          "allOf" => [
            %{"$ref" => @common <> "#/$defs/ComponentCommon"},
            %{"$ref" => id <> "#/components/" <> name}
          ]
        }

        {name, JSV.build!(schema, resolver: @resolver)}
      end)

    functions =
      catalog["functions"]
      |> Map.keys()
      |> MapSet.new()

    %{
      id: id,
      components: components,
      functions: functions,
      instructions: catalog["instructions"],
      lines: WardrikA2UI.Reference.describe_components(catalog),
      function_lines: WardrikA2UI.Reference.describe_functions(catalog)
    }
  end

  write_reference = fn lines, function_lines ->
    [
      "Components:",
      lines,
      "",
      "Functions:",
      function_lines,
      "",
      WardrikA2UI.Reference.describe_shared()
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  @basic_catalog build.(@basic)
  @wardrik_catalog build.(@wardrik)
  @basic_reference write_reference.(@basic_catalog.lines, @basic_catalog.function_lines)
  @wardrik_reference @basic_catalog.lines
                     |> Enum.concat(@wardrik_catalog.lines)
                     |> Enum.sort()
                     |> write_reference.(@basic_catalog.function_lines)

  @doc "Returns A2UI's basic catalog: 18 components, such as `Text` and `Button`, and 14 functions."
  @spec basic() :: t()
  def basic do
    %__MODULE__{
      id: @basic,
      components: @basic_catalog.components,
      functions: @basic_catalog.functions,
      instructions: @basic_catalog.instructions,
      reference: @basic_reference
    }
  end

  @doc """
  Returns Wardrik's catalog: every component and function of the basic catalog, with `Chart`,
  which draws values over time, `Table`, which lists records in columns, and `KeyValue`, which
  lists labeled values. A surface that uses it can mix them with the basic components.
  """
  @spec wardrik() :: t()
  def wardrik do
    %__MODULE__{
      id: @wardrik,
      components: Map.merge(@basic_catalog.components, @wardrik_catalog.components),
      functions: @basic_catalog.functions,
      instructions: @wardrik_catalog.instructions <> "\n\n" <> @basic_catalog.instructions,
      reference: @wardrik_reference
    }
  end

  @doc """
  Checks `component` against the catalog's schema for its type.

  The error's `:path` points into the component, such as `/text`. A surface puts the component's place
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
