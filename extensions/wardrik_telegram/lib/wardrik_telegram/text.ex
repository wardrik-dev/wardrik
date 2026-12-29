defmodule WardrikTelegram.Text do
  @moduledoc """
  Builds the text of Telegram messages: escaped, clipped, and split to Telegram's limits.

  The bot's own messages are HTML. An agent's reply is Markdown, which Telegram lays out itself in
  a rich message.
  """

  @plain ~w(b strong i em u ins s del code br sub sup details summary)
  @markdown ~r/([\\*_~`|>#\[\]()=$<-])/
  @code ~r/\\.|```.*?(?:```|\z)|~~~.*?(?:~~~|\z)|`[^`\n]+`/s
  @tag ~r/<(?=\/?([a-zA-Z][a-zA-Z0-9-]*)|[!?])/
  @media ~r/!(?=\[)/

  @doc """
  Returns `text` escaped for HTML, so that it shows as written.

      WardrikTelegram.Text.escape("a < b")
      #=> "a &lt; b"
  """
  @spec escape(String.t()) :: String.t()
  def escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  @doc "Returns `text` with Markdown's characters escaped, so that it shows as written in a rich message."
  @spec escape_markdown(String.t()) :: String.t()
  def escape_markdown(text), do: Regex.replace(@markdown, text, "\\\\\\1")

  @doc "Returns `text` as inline code in HTML."
  @spec code(String.t()) :: String.t()
  def code(text), do: "<code>" <> escape(text) <> "</code>"

  @doc "Returns `text` as a code block in HTML."
  @spec code_block(String.t()) :: String.t()
  def code_block(text), do: "<pre>" <> escape(text) <> "</pre>"

  @doc "Returns `text` cut to `max` characters. Cut text ends in `…`."
  @spec clip(String.t(), pos_integer()) :: String.t()
  def clip(text, max) do
    if String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text
  end

  @doc """
  Returns an agent's Markdown with only text in it.

  A rich message can hold media, which Telegram fetches from its URL, and buttons that act as the
  bot's own. An agent repeats text from outside, so an image becomes a link, and any HTML tag that
  does more than format text shows as written. Code stays as it is.
  """
  @spec keep_text(String.t()) :: String.t()
  def keep_text(markdown) do
    @code
    |> Regex.split(markdown, include_captures: true)
    |> Enum.with_index()
    |> Enum.map_join(&keep_part/1)
  end

  defp keep_part({code, index}) when rem(index, 2) == 1, do: code

  defp keep_part({text, _index}) do
    linked = Regex.replace(@media, text, "")
    Regex.replace(@tag, linked, &keep_tag/2)
  end

  defp keep_tag(bracket, name) do
    if String.downcase(name) in @plain, do: bracket, else: "\\" <> bracket
  end

  @doc """
  Splits `text` into parts of at most `max` characters. Each part ends at a line break where it
  can, else at a space.

      WardrikTelegram.Text.split(long_reply, 30_000)
      #=> ["The first part…", "…the rest."]
  """
  @spec split(String.t(), pos_integer()) :: [String.t()]
  def split(text, max) do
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
