defmodule WardrikA2UI.Pointer do
  @moduledoc """
  Reads and writes a surface's data model by JSON Pointer (RFC 6901). A2UI binds values by JSON
  Pointer.

      iex> WardrikA2UI.Pointer.fetch(%{"user" => %{"name" => "Ana"}}, "/user/name")
      {:ok, "Ana"}

      iex> WardrikA2UI.Pointer.put(%{}, "/user/name", "Ana")
      %{"user" => %{"name" => "Ana"}}

  A path is normalized first: repeated slashes collapse, and a trailing slash is dropped. A relative
  path, one without a leading slash, is joined to a base path with `join/2`.
  """

  @doc """
  Returns the value at `path`, or `:error` when nothing is there.

  An array is indexed by the decimal position of its item.
  """
  @spec fetch(term(), String.t()) :: {:ok, term()} | :error
  def fetch(data, path) do
    path
    |> split()
    |> Enum.reduce_while({:ok, data}, &step_into/2)
  end

  @doc """
  Sets the value at `path`, creating the maps on the way. A `nil` value removes the key, and `"/"`
  replaces the whole model.
  """
  @spec put(term(), String.t(), term()) :: term()
  def put(data, path, value) do
    keys = split(path)
    write(data, keys, value)
  end

  @doc """
  Joins `path` to `base` when `path` is relative, and normalizes it.

      iex> WardrikA2UI.Pointer.join("/users/0", "name")
      "/users/0/name"

      iex> WardrikA2UI.Pointer.join("/users/0", "/company")
      "/company"
  """
  @spec join(String.t(), String.t()) :: String.t()
  def join(_base, "/" <> _absolute = path), do: normalize(path)
  def join(base, relative), do: normalize(base <> "/" <> relative)

  @doc "Collapses repeated slashes and drops a trailing slash, keeping `/` for the root."
  @spec normalize(String.t()) :: String.t()
  def normalize(path) do
    path
    |> String.split("/", trim: true)
    |> Enum.reject(&(&1 == "."))
    |> join_keys()
  end

  defp join_keys([]), do: "/"
  defp join_keys(keys), do: Enum.join(["" | keys], "/")

  defp split(path) do
    path
    |> normalize()
    |> String.split("/", trim: true)
    |> Enum.map(&unescape/1)
  end

  defp unescape(key) do
    key
    |> String.replace("~1", "/")
    |> String.replace("~0", "~")
  end

  defp step_into(key, {:ok, %{} = map}) do
    case Map.fetch(map, key) do
      {:ok, value} -> {:cont, {:ok, value}}
      :error -> {:halt, :error}
    end
  end

  defp step_into(key, {:ok, list}) when is_list(list) do
    size = length(list)

    case parse_index(key, size) do
      {:ok, index} -> {:cont, {:ok, Enum.at(list, index)}}
      :error -> {:halt, :error}
    end
  end

  defp step_into(_key, _scalar), do: {:halt, :error}

  defp write(_data, [], value), do: value

  defp write(%{} = map, [key], nil), do: Map.delete(map, key)

  defp write(%{} = map, [key | rest], value) do
    written =
      map
      |> Map.get(key, %{})
      |> write(rest, value)

    Map.put(map, key, written)
  end

  defp write(list, [key | rest], value) when is_list(list) do
    size = length(list) + 1

    case parse_index(key, size) do
      {:ok, index} -> write_item(list, index, rest, value)
      :error -> list
    end
  end

  defp write(_scalar, keys, value), do: write(%{}, keys, value)

  defp write_item(list, index, [], nil), do: List.delete_at(list, index)

  defp write_item(list, index, rest, value) when index == length(list) do
    item = write(%{}, rest, value)
    list ++ [item]
  end

  defp write_item(list, index, rest, value),
    do: List.update_at(list, index, &write(&1, rest, value))

  defp parse_index(key, size) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 and index < size -> {:ok, index}
      _other -> :error
    end
  end
end
