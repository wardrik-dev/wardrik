defmodule WardrikA2UI.Schemas do
  @moduledoc false

  @behaviour JSV.Resolver

  @files :wardrik_a2ui
         |> Application.app_dir("priv/{v1_0,wardrik}/**/*.json")
         |> Path.wildcard()
         |> Enum.sort()

  for file <- @files, do: @external_resource(file)

  @schemas Map.new(@files, fn file ->
             schema =
               file
               |> File.read!()
               |> JSON.decode!()

             {schema["$id"], schema}
           end)

  @common "https://a2ui.org/specification/v1_0/common_types.json"

  @doc "Returns the schema whose `$id` is `id`."
  @spec fetch!(String.t()) :: map()
  def fetch!(id), do: Map.fetch!(@schemas, id)

  @impl JSV.Resolver
  def resolve(uri, _opts) do
    case String.ends_with?(uri, "/common_types.json") do
      true -> {:normal, Map.fetch!(@schemas, @common)}
      false -> fetch_schema(uri)
    end
  end

  defp fetch_schema(uri) do
    case Map.fetch(@schemas, uri) do
      {:ok, schema} -> {:normal, schema}
      :error -> {:error, {:unknown_schema, uri}}
    end
  end
end
