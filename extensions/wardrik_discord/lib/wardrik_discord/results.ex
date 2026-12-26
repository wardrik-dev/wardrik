defmodule WardrikDiscord.Results do
  @moduledoc """
  Shows what an operation returned, as the answer to a slash command.

    * A result that holds one list shows each item on a line: its display name, ID or name in bold, then its
      other plain values. An empty list says so.
    * Any other result shows each plain value on a line, under its name.
    * An agent shows as its display name and its ID.
    * Any other value that is a list or an object shows as JSON.
    * A `url` gets a button that opens it, and a `code` shows for a device sign-in.

  The answer is clipped to one message.
  """

  alias WardrikDiscord.Components
  alias WardrikDiscord.Text

  @labels ~w(display_name id name provider agent title key)
  @max_item 300

  @doc """
  Returns the message that shows `result`.

      WardrikDiscord.Results.message(%{"agents" => [%{"id" => "acme/triage", "status" => "idle"}]})
      #=> %{content: "**acme/triage** · status: idle", components: []}
  """
  @spec message(term()) :: map()
  def message(result) do
    content =
      result
      |> describe()
      |> Text.clip(2_000)

    %{content: content, components: link(result)}
  end

  defp describe(%{} = result) when map_size(result) == 0, do: "Done."

  defp describe(%{} = result) do
    case Enum.filter(result, fn {_key, value} -> is_list(value) end) do
      [{_key, []}] when map_size(result) <= 2 -> "None."
      [{_key, items}] when map_size(result) <= 2 -> Enum.map_join(items, "\n", &describe_item/1)
      _other -> Enum.map_join(result, "\n", &describe_field/1)
    end
  end

  defp describe(result) when is_list(result), do: Enum.map_join(result, "\n", &describe_item/1)
  defp describe(result), do: describe_value(result)

  defp describe_item(%{} = item) do
    label = Enum.find_value(@labels, &label(item[&1]))

    rest =
      item
      |> Enum.reject(fn {key, value} -> is_nil(value) or (key in @labels and value == label) end)
      |> Enum.map_join(" · ", fn {key, value} -> "#{key}: #{describe_value(value)}" end)

    [label && "**#{Text.escape(label)}**", rest]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
    |> Text.clip(@max_item)
  end

  defp describe_item(item), do: describe_value(item)

  defp label(value) when is_binary(value), do: value
  defp label(_value), do: nil

  defp describe_field({key, value}), do: "**#{Text.escape(key)}**: #{describe_value(value)}"

  defp describe_value(value) when is_binary(value), do: Text.escape(value)
  defp describe_value(nil), do: "-"

  defp describe_value(%{"id" => id, "display_name" => name}),
    do: "#{Text.escape(name)} (#{Text.code(id)})"

  defp describe_value(value) when is_map(value) or is_list(value) do
    value
    |> JSON.encode!()
    |> Text.clip(@max_item)
    |> Text.code()
  end

  defp describe_value(value), do: to_string(value)

  defp link(%{"url" => "http" <> _rest = url}),
    do: [Components.row([Components.link("Open", url)])]

  defp link(_result), do: []
end
