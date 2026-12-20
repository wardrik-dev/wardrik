defmodule WardrikA2UI.Surfaces do
  @moduledoc """
  The surfaces an agent has created, built from its messages in order.

      surfaces = WardrikA2UI.Surfaces.new([WardrikA2UI.Catalog.basic()])
      {:ok, surfaces} = WardrikA2UI.Surfaces.apply(surfaces, message)

    * `createSurface` adds a surface. Creating one that exists is an `"INTEGRITY_ERROR"`.
    * `updateComponents` adds or replaces components, and `updateDataModel` sets data.
    * `deleteSurface` removes a surface, and deleting one that doesn't exist does nothing.
    * `callRendererFunction` and `agentFunctionResponse` are refused with `"NOT_SUPPORTED"`.

  A refused message changes nothing. Its error can go back to the agent with
  `WardrikA2UI.Error.to_message/1`.
  """

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Surface

  @enforce_keys [:catalogs, :surfaces]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          catalogs: [Catalog.t(), ...],
          surfaces: %{String.t() => Surface.t()}
        }

  @doc """
  Returns no surfaces yet, drawn from `catalogs`. A surface that names no catalog uses the first.
  """
  @spec new([Catalog.t(), ...]) :: t()
  def new([_first | _rest] = catalogs), do: %__MODULE__{catalogs: catalogs, surfaces: %{}}

  @doc "Applies one agent-to-renderer message."
  @spec apply(t(), map()) :: {:ok, t()} | {:error, Error.t()}
  def apply(%__MODULE__{} = surfaces, message) do
    with {:ok, message} <- WardrikA2UI.validate(message),
         do: apply_valid(surfaces, message)
  end

  @doc """
  Keeps `surface` in place of the surface with its ID, for example after a person enters data in
  it with `WardrikA2UI.Surface.put_data/3`.
  """
  @spec put(t(), Surface.t()) :: t()
  def put(%__MODULE__{} = surfaces, %Surface{} = surface), do: keep(surfaces, surface)

  @doc "Returns the surface `id`, or `:error` when there is none."
  @spec fetch(t(), String.t()) :: {:ok, Surface.t()} | :error
  def fetch(%__MODULE__{} = surfaces, id), do: Map.fetch(surfaces.surfaces, id)

  defp apply_valid(surfaces, %{"createSurface" => %{"surfaceId" => id} = body}) do
    case Map.has_key?(surfaces.surfaces, id) do
      true -> {:error, refuse("INTEGRITY_ERROR", id, "The surface #{id} exists already.")}
      false -> create(surfaces, body)
    end
  end

  defp apply_valid(surfaces, %{"updateComponents" => %{"surfaceId" => id} = body}) do
    with {:ok, surface} <- find(surfaces, id),
         {:ok, surface} <- put_components(surface, body["components"]),
         do: {:ok, keep(surfaces, surface)}
  end

  defp apply_valid(surfaces, %{"updateDataModel" => %{"surfaceId" => id} = body}) do
    path = Map.get(body, "path", "/")

    with {:ok, surface} <- find(surfaces, id) do
      updated = Surface.put_data(surface, path, body["value"])
      {:ok, keep(surfaces, updated)}
    end
  end

  defp apply_valid(surfaces, %{"deleteSurface" => %{"surfaceId" => id}}) do
    remaining = Map.delete(surfaces.surfaces, id)
    {:ok, %{surfaces | surfaces: remaining}}
  end

  defp apply_valid(_surfaces, message) do
    [kind] =
      message
      |> Map.delete("version")
      |> Map.keys()

    {:error, %Error{code: "NOT_SUPPORTED", message: "This renderer doesn't take #{kind}."}}
  end

  defp create(surfaces, body) do
    created =
      body
      |> Surface.create(surfaces.catalogs)
      |> place_error("/createSurface")

    with {:ok, surface} <- created,
         do: {:ok, keep(surfaces, surface)}
  end

  defp put_components(surface, components) do
    surface
    |> Surface.put_components(components)
    |> place_error("/updateComponents")
  end

  defp place_error({:error, %Error{path: "/" <> _rest = path} = error}, message),
    do: {:error, %{error | path: message <> path}}

  defp place_error(result, _message), do: result

  defp find(surfaces, id) do
    case fetch(surfaces, id) do
      {:ok, surface} -> {:ok, surface}
      :error -> {:error, refuse("SURFACE_NOT_FOUND", id, "There is no surface #{id}.")}
    end
  end

  defp keep(surfaces, surface),
    do: %{surfaces | surfaces: Map.put(surfaces.surfaces, surface.id, surface)}

  defp refuse(code, id, message), do: %Error{code: code, message: message, surface_id: id}
end
