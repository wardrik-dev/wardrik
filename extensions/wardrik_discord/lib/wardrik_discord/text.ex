defmodule WardrikDiscord.Text do
  @moduledoc "Builds the text of Discord messages: escaped, clipped, and split to Discord's limits."

  @max_message 2_000
  @markdown ~r/([\\*_~`|>#\[\]()-])/

  @doc """
  Returns `text` with Discord's Markdown characters escaped, so that it shows as written.

  Names, notes and reasons that a person, an agent or a tool wrote go through this before they
  join a message's own formatting.

      WardrikDiscord.Text.escape("**now** _please_")
      #=> "\\\\*\\\\*now\\\\*\\\\* \\\\_please\\\\_"
  """
  @spec escape(String.t()) :: String.t()
  def escape(text), do: Regex.replace(@markdown, text, "\\\\\\1")

  @doc """
  Returns `text` as inline code. A backquote in `text` shows as `'`, since inline code can't hold
  one.
  """
  @spec code(String.t()) :: String.t()
  def code(text), do: "`" <> String.replace(text, "`", "'") <> "`"

  @doc "Returns `text` as a code block. Three backquotes in `text` show as `'''`."
  @spec code_block(String.t()) :: String.t()
  def code_block(text), do: "```\n" <> String.replace(text, "```", "'''") <> "\n```"

  @doc "Returns `text` cut to `max` characters. Cut text ends in `…`."
  @spec clip(String.t(), pos_integer()) :: String.t()
  def clip(text, max) do
    if String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text
  end

  @doc """
  Splits `text` into parts that each fit one message, of at most `max` characters, 2,000 unless
  given. Each part ends at a line break where it can, else at a space.

      WardrikDiscord.Text.split(long_reply)
      #=> ["The first part…", "…the rest."]
  """
  @spec split(String.t(), pos_integer()) :: [String.t()]
  def split(text, max \\ @max_message) do
    if String.length(text) <= max, do: [text], else: split_long(text, max)
  end

  defp split_long(text, max) do
    head = String.slice(text, 0, max)
    cut = find_cut(head, max)
    {part, rest} = String.split_at(text, cut)
    [String.trim_trailing(part) | split(String.trim_leading(rest, "\n"), max)]
  end

  defp find_cut(head, max) do
    reversed =
      head
      |> String.graphemes()
      |> Enum.reverse()

    Enum.find_value(["\n", " "], max, &find_last(reversed, &1, max))
  end

  defp find_last(reversed, separator, max) do
    case Enum.find_index(reversed, &(&1 == separator)) do
      at when is_integer(at) and max - at > div(max, 2) -> max - at
      _none -> nil
    end
  end
end
