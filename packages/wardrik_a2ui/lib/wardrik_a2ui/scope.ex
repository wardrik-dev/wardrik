defmodule WardrikA2UI.Scope do
  @moduledoc """
  Where a component is evaluated: its surface, the path that relative bindings start from, and the
  template items it sits in.

    * `:surface` - the surface, for its data model and catalog.
    * `:path` - the base for relative paths: `"/"` at the root, `"/users/0"` in a template item.
    * `:indexes` - the template indexes, innermost first. `@index` reads the first one, and is an
      error when the list is empty.
    * `:depth` - how deep the component sits. `WardrikA2UI.Surface.children/3` gives no children
      past 50, which also stops a component list that refers back to itself.
  """

  alias WardrikA2UI.Pointer
  alias WardrikA2UI.Surface

  @enforce_keys [:surface, :path, :indexes, :depth]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          surface: Surface.t(),
          path: String.t(),
          indexes: [non_neg_integer()],
          depth: non_neg_integer()
        }

  @max_depth 50

  @doc "Returns the scope of the surface's root component."
  @spec root(Surface.t()) :: t()
  def root(surface), do: %__MODULE__{surface: surface, path: "/", indexes: [], depth: 0}

  @doc "Returns the scope of a child component."
  @spec nest(t()) :: t()
  def nest(%__MODULE__{} = scope), do: %{scope | depth: scope.depth + 1}

  @doc """
  Returns the scope of a template's item, at the absolute path `item`, such as `"/people/0"`. The
  item's index is the path's last key.
  """
  @spec enter(t(), String.t()) :: t()
  def enter(%__MODULE__{} = scope, item) do
    index =
      item
      |> String.split("/")
      |> List.last()
      |> String.to_integer()

    %{scope | path: item, indexes: [index | scope.indexes], depth: scope.depth + 1}
  end

  @doc "Returns the absolute path that `path` names in this scope."
  @spec locate(t(), String.t()) :: String.t()
  def locate(%__MODULE__{} = scope, path), do: Pointer.join(scope.path, path)

  @doc "Whether a component in this scope may still have children."
  @spec deeper?(t()) :: boolean()
  def deeper?(%__MODULE__{depth: depth}), do: depth < @max_depth
end
