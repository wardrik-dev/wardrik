defmodule WardrikDaemon.PlainTextTest do
  use ExUnit.Case, async: true

  @name ~r/\bWardrik\b(?![.-]\w)/

  defp collect_texts(%{} = map) do
    map
    |> Map.drop(["info", "default"])
    |> Map.values()
    |> collect_texts()
  end

  defp collect_texts(list) when is_list(list), do: Enum.flat_map(list, &collect_texts/1)
  defp collect_texts(text) when is_binary(text), do: [text]
  defp collect_texts(_value), do: []

  defp read_priv(name) do
    :wardrik_daemon
    |> Application.app_dir("priv/" <> name)
    |> File.read!()
  end

  test "prompts and the API's descriptions never name the product, since a deployment may run under a name of its own" do
    prompts = Enum.map(["front_door.md", "mcp_instructions.md"], &read_priv/1)

    descriptions =
      "openapi.json"
      |> read_priv()
      |> JSON.decode!()
      |> collect_texts()

    assert Enum.filter(prompts ++ descriptions, &Regex.match?(@name, &1)) == []
  end
end
