defmodule WardrikProtocol.PlainTextTest do
  use ExUnit.Case, async: true

  @name ~r/\bWardrik\b(?![.-]\w)/

  defp collect_texts(%{} = map) do
    map
    |> Map.drop(["info"])
    |> Map.values()
    |> collect_texts()
  end

  defp collect_texts(list) when is_list(list), do: Enum.flat_map(list, &collect_texts/1)
  defp collect_texts(text) when is_binary(text), do: [text]
  defp collect_texts(_value), do: []

  defp find_named(path) do
    file = Path.basename(path)

    path
    |> File.read!()
    |> JSON.decode!()
    |> collect_texts()
    |> Enum.filter(&Regex.match?(@name, &1))
    |> Enum.map(&{file, &1})
  end

  test "no schema's text names the product, since a deployment may run under a name of its own" do
    named =
      :wardrik_protocol
      |> Application.app_dir("priv/v1/*.json")
      |> Path.wildcard()
      |> Enum.flat_map(&find_named/1)

    assert named == []
  end
end
