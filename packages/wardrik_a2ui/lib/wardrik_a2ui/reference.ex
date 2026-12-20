defmodule WardrikA2UI.Reference do
  @moduledoc false

  @shared """
  Types: DynamicString, DynamicNumber, DynamicBoolean and DynamicStringList take a value, a binding
  {"@path": "/a/b"}, or a function call {"@call": "name", "args": {...}}. Inside a template, a path
  without a leading slash is relative to the item. Child is a component ID. ChildList is a list of
  component IDs, or a template {"componentId": "item", "path": "/items"}. Action is
  {"event": {"name": "...", "context": {...}, "userMessage": "..."}}, which sends the click to you,
  or {"functionCall": {"@call": "openUrl", "args": {"url": "https://..."}}}. Checks is a list of
  {"condition": DynamicBoolean, "message": "..."}. Every component takes "id", and may take
  "weight" inside a Row or Column and "@accessibility": {"label": "..."}. A property ending in ?
  is optional.
  """

  @doc "Describes each component of `catalog`, the decoded catalog JSON, on one line."
  @spec describe_components(map()) :: [String.t()]
  def describe_components(catalog) do
    catalog["components"]
    |> Enum.sort()
    |> Enum.map(fn {name, schema} -> "#{name}(#{describe_properties(schema)})" end)
  end

  @doc "Describes each function of `catalog`, with its arguments, on one line."
  @spec describe_functions(map()) :: [String.t()]
  def describe_functions(catalog) do
    catalog["functions"]
    |> Enum.sort()
    |> Enum.map(fn {name, schema} ->
      args = get_in(schema, ["properties", "args"])
      "#{name}(#{describe_properties(args)})"
    end)
  end

  @doc "Says what the types that components share take."
  @spec describe_shared() :: String.t()
  def describe_shared, do: @shared

  defp describe_properties(nil), do: ""

  defp describe_properties(schema) do
    parts = list_parts(schema)
    required = Enum.flat_map(parts, &Map.get(&1, "required", []))

    parts
    |> Enum.flat_map(&Map.get(&1, "properties", %{}))
    |> Enum.reject(fn {name, _property} -> name in ["component", "weight"] end)
    |> Enum.concat(list_checks(schema))
    |> Enum.map_join(", ", fn {name, property} ->
      "#{name}#{mark_optional(name, required)}: #{describe_type(property)}"
    end)
  end

  defp list_parts(%{"allOf" => parts}), do: parts
  defp list_parts(schema), do: [schema]

  defp list_checks(%{"allOf" => [%{"$ref" => ref} | _rest]}) do
    if String.ends_with?(ref, "Checkable"), do: [{"@checks", %{"$ref" => "#/Checks"}}], else: []
  end

  defp list_checks(_schema), do: []

  defp mark_optional(name, required), do: if(name in required, do: "", else: "?")

  defp describe_type(%{"$ref" => ref}) do
    ref
    |> String.split("/")
    |> List.last()
  end

  defp describe_type(%{"enum" => values}), do: Enum.join(values, "|")
  defp describe_type(%{"const" => value}), do: JSON.encode!(value)

  defp describe_type(%{"oneOf" => choices}),
    do: Enum.map_join(choices, " or ", &describe_type/1)

  defp describe_type(%{"type" => "array", "items" => %{"properties" => _properties} = items}),
    do: "[{#{describe_properties(items)}}]"

  defp describe_type(%{"type" => "array", "items" => items}), do: "[#{describe_type(items)}]"
  defp describe_type(%{"type" => types}) when is_list(types), do: Enum.join(types, "|")
  defp describe_type(%{"type" => type}), do: type
  defp describe_type(_schema), do: "any"
end
