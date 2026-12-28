defmodule WardrikA2UI.Surface do
  @moduledoc """
  One surface: its components, its data model and the catalogs it draws from.

    * `:id` - its `surfaceId`.
    * `:catalog_id` - its default catalog. A surface whose `createSurface` names none uses the
      first catalog the renderer gives.
    * `:catalogs` - the catalogs the renderer draws, by `catalogId`.
    * `:components` - its components by `id`. `"root"` is drawn first.
    * `:data` - its data model.
    * `:send_data_model` - whether its data model goes to the agent with each action.

  `WardrikA2UI.Surfaces.apply/2` builds and updates surfaces from messages. A renderer reads one
  with `fetch_component/2`, `children/2` and `WardrikA2UI.Expression`, and writes what a person
  enters with `put_data/3`.
  """

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Expression
  alias WardrikA2UI.Pointer
  alias WardrikA2UI.Scope

  @enforce_keys [:id, :catalog_id, :catalogs, :components, :data, :send_data_model]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          id: String.t(),
          catalog_id: String.t(),
          catalogs: %{String.t() => Catalog.t()},
          components: %{String.t() => map()},
          data: term(),
          send_data_model: boolean()
        }

  @doc """
  Creates a surface from the body of a `createSurface` message, drawing from `catalogs`. Its data
  model is applied before its components, because the A2UI spec sets that order.
  """
  @spec create(map(), [Catalog.t(), ...]) :: {:ok, t()} | {:error, Error.t()}
  def create(%{"surfaceId" => id} = body, [first | _rest] = catalogs) do
    surface = %__MODULE__{
      id: id,
      catalog_id: Map.get(body, "catalogId", first.id),
      catalogs: Map.new(catalogs, &{&1.id, &1}),
      components: %{},
      data: Map.get(body, "dataModel", %{}),
      send_data_model: Map.get(body, "sendDataModel", false)
    }

    components = Map.get(body, "components", [])

    with :ok <- find_catalog(surface, surface.catalog_id),
         do: put_components(surface, components)
  end

  @doc """
  Adds or replaces `components` by `id`. Each is checked against its catalog first, and none is
  kept when one fails. The error's `:path` starts at `/components`, the list's key in both
  `createSurface` and `updateComponents`.
  """
  @spec put_components(t(), [map()]) :: {:ok, t()} | {:error, Error.t()}
  def put_components(%__MODULE__{} = surface, components) do
    checked =
      components
      |> Enum.with_index()
      |> Enum.reduce_while(:ok, fn {component, index}, :ok ->
        case check_component(surface, component) do
          :ok ->
            {:cont, :ok}

          {:error, error} ->
            {:halt, {:error, place_error(error, surface, "/components/#{index}")}}
        end
      end)

    with :ok <- checked do
      added = Map.new(components, &{&1["id"], &1})
      {:ok, %{surface | components: Map.merge(surface.components, added)}}
    end
  end

  @doc """
  Sets the data at `path` (a JSON Pointer). An `updateDataModel` message sets data this way, and so
  does an input that writes what a person enters. A `nil` value removes the key, and `"/"`
  replaces the whole model.
  """
  @spec put_data(t(), String.t(), term()) :: t()
  def put_data(%__MODULE__{} = surface, path, value),
    do: %{surface | data: Pointer.put(surface.data, path, value)}

  @doc "Returns the component `id`, or `:error` while it hasn't arrived."
  @spec fetch_component(t(), String.t()) :: {:ok, map()} | :error
  def fetch_component(%__MODULE__{} = surface, id), do: Map.fetch(surface.components, id)

  @doc """
  Lists the children that `children` names, each with the scope to evaluate it in.

  `children` is a component's `ChildList` or `Child`: a list of ids, a template
  (`%{"componentId" => id, "path" => path}`), which repeats `id` for each item of the list at
  `path`, or one id. Past a depth of 50 it lists none.
  """
  @spec children(Scope.t(), [String.t()] | map() | String.t()) :: [{String.t(), Scope.t()}]
  def children(%Scope{} = scope, children) do
    case Scope.deeper?(scope) do
      true -> expand(scope, children)
      false -> []
    end
  end

  @doc """
  Returns the surface's text: what its `Text` components say, and a summary of each series of
  its charts, from the root down, one per line.

  It stands in for the surface where components can't be drawn.
  """
  @spec text(t()) :: String.t()
  def text(%__MODULE__{} = surface) do
    surface
    |> Scope.root()
    |> collect_text("root")
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp expand(scope, %{"componentId" => id, "path" => path}) do
    absolute = Scope.locate(scope, path)

    case Pointer.fetch(scope.surface.data, absolute) do
      {:ok, items} when is_list(items) ->
        items
        |> Enum.with_index()
        |> Enum.map(fn {_item, index} -> {id, enter_item(scope, absolute, index)} end)

      _missing ->
        []
    end
  end

  defp expand(scope, ids) when is_list(ids), do: Enum.map(ids, &{&1, Scope.nest(scope)})
  defp expand(scope, id) when is_binary(id), do: [{id, Scope.nest(scope)}]

  defp enter_item(scope, list, index) do
    position = Integer.to_string(index)
    item = Pointer.join(list, position)
    Scope.enter(scope, item)
  end

  defp collect_text(scope, id) do
    case fetch_component(scope.surface, id) do
      {:ok, component} -> collect_component_text(scope, component)
      :error -> []
    end
  end

  defp collect_component_text(scope, %{"component" => "Text", "text" => text}) do
    resolved =
      scope
      |> Expression.read(text)
      |> WardrikA2UI.Conversion.to_text()

    [resolved]
  end

  defp collect_component_text(scope, %{"component" => "Chart"} = chart) do
    title =
      scope
      |> Expression.read(chart["title"])
      |> WardrikA2UI.Conversion.to_text()

    lines =
      scope
      |> WardrikA2UI.Series.read(chart)
      |> Enum.map(&WardrikA2UI.Series.summarize(&1, chart["unit"]))

    [title | lines]
  end

  defp collect_component_text(scope, %{"component" => "Table"} = table) do
    scope
    |> WardrikA2UI.Table.read(table)
    |> WardrikA2UI.Table.summarize()
  end

  defp collect_component_text(scope, %{"component" => "KeyValue"} = key_value) do
    scope
    |> WardrikA2UI.KeyValue.read(key_value)
    |> WardrikA2UI.KeyValue.summarize()
  end

  defp collect_component_text(scope, component) do
    component
    |> list_child_refs()
    |> Enum.flat_map(&children(scope, &1))
    |> Enum.flat_map(fn {id, child_scope} -> collect_text(child_scope, id) end)
  end

  defp list_child_refs(component) do
    tabs =
      component
      |> Map.get("tabs", [])
      |> Enum.map(& &1["child"])

    refs = [component["child"], component["children"], component["trigger"] | tabs]
    Enum.reject(refs, &is_nil/1)
  end

  defp check_component(surface, component) do
    catalog_id = Map.get(component, "@catalogId", surface.catalog_id)

    with :ok <- find_catalog(surface, catalog_id),
         do: Catalog.check(surface.catalogs[catalog_id], component)
  end

  defp find_catalog(surface, catalog_id) do
    case Map.has_key?(surface.catalogs, catalog_id) do
      true ->
        :ok

      false ->
        {:error,
         %Error{
           code: "CATALOG_NOT_FOUND",
           message: "The renderer doesn't draw the catalog #{catalog_id}.",
           surface_id: surface.id
         }}
    end
  end

  defp place_error(%Error{path: nil} = error, surface, at),
    do: %{error | surface_id: surface.id, path: at}

  defp place_error(%Error{path: path} = error, surface, at),
    do: %{error | surface_id: surface.id, path: at <> path}
end
