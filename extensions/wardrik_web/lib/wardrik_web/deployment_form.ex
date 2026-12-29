defmodule WardrikWeb.DeploymentForm do
  @moduledoc """
  Turns the settings that a daemon's `config.save` takes into a form, and back.

  The form has one field for each setting, named by the last key of its path: `max_per_node` is
  `agents.max_per_node` in `config.yaml`. A setting that's a map by name, such as
  `models.endpoints`, is a list of rows, so that people can add and remove each one.
  """

  alias WardrikWeb.Form

  @rows %{
    "max_concurrency" => %{name: "model", value: "calls"},
    "fallbacks" => %{name: "model", value: "fallbacks"},
    "limits" => %{name: "provider"},
    "endpoints" => %{name: "name"},
    "services" => %{name: "service"},
    "orgs" => %{name: "org"},
    "shared" => %{name: "agent"}
  }

  @enforce_keys [:schema, :paths]
  defstruct @enforce_keys

  @typedoc "The form's JSON Schema, and the path of the setting each field holds."
  @type t() :: %__MODULE__{schema: map(), paths: %{String.t() => [String.t()]}}

  @doc "Builds the form for the settings that `schema` describes."
  @spec new(map()) :: t()
  def new(schema) do
    paths =
      schema
      |> list_paths()
      |> Map.new(&{List.last(&1), &1})

    properties =
      Map.new(paths, fn {field, path} ->
        setting = Enum.reduce(path, schema, & &2["properties"][&1])
        {field, build_field(@rows[field], setting)}
      end)

    %__MODULE__{schema: %{"type" => "object", "properties" => properties}, paths: paths}
  end

  @doc "Returns the params that fill the form with `settings`."
  @spec fill(t(), map()) :: map()
  def fill(%__MODULE__{} = form, settings) do
    shown = for {field, value} <- list(form, settings), into: %{}, do: {field, value}
    Form.params(form.schema, shown) || %{}
  end

  @doc "Reads submitted `params` as settings. An empty field leaves its setting out."
  @spec read(t(), map()) :: {:ok, map()} | {:error, String.t()}
  def read(%__MODULE__{} = form, params) do
    case Form.read(form.schema, params) do
      {:ok, fields} -> {:ok, Enum.reduce(fields, %{}, &put_setting(&1, &2, form.paths))}
      :none -> {:ok, %{}}
      {:error, why} -> {:error, why}
    end
  end

  @doc """
  Returns each field that `settings` has a value for, with the form's value.

      [{"max_per_node", 200}, {"max_concurrency", [%{"model" => "openai:gpt-5", "calls" => 8}]}]
  """
  @spec list(t(), map()) :: [{String.t(), term()}]
  def list(%__MODULE__{paths: paths}, settings) do
    for {field, path} <- paths,
        value = get_in(settings, path),
        value != nil,
        do: {field, split_rows(@rows[field], value)}
  end

  @doc "Returns whether the field holds rows, so that `config.yaml` and the form can each have some."
  @spec rows?(String.t()) :: boolean()
  def rows?(field), do: is_map_key(@rows, field)

  defp list_paths(%{"properties" => properties}) do
    for {key, schema} <- properties, path <- list_paths(schema), do: [key | path]
  end

  defp list_paths(_setting), do: [[]]

  defp build_field(nil, setting), do: setting

  defp build_field(%{name: name} = row, %{"additionalProperties" => value} = setting) do
    %{
      "type" => "array",
      "description" => setting["description"],
      "items" => build_row(row, name, value)
    }
  end

  defp build_row(%{value: key}, name, value),
    do: %{
      "type" => "object",
      "required" => [name, key],
      "properties" => %{name => %{"type" => "string"}, key => value}
    }

  defp build_row(_row, name, value),
    do: %{
      "type" => "object",
      "required" => [name | Map.get(value, "required", [])],
      "properties" => Map.put(value["properties"], name, %{"type" => "string"})
    }

  defp split_rows(nil, value), do: value

  defp split_rows(%{name: name, value: key}, map),
    do: for({named, value} <- map, do: %{name => named, key => value})

  defp split_rows(%{name: name}, map),
    do: for({named, value} <- map, do: Map.put(value, name, named))

  defp join_rows(nil, value), do: value

  defp join_rows(%{name: name, value: key}, rows), do: Map.new(rows, &{&1[name], &1[key]})
  defp join_rows(%{name: name}, rows), do: Map.new(rows, &Map.pop!(&1, name))

  defp put_setting({field, value}, settings, paths) do
    path = Enum.map(paths[field], &Access.key(&1, %{}))
    put_in(settings, path, join_rows(@rows[field], value))
  end
end
