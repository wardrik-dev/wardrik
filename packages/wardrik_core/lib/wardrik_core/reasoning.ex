defmodule WardrikCore.Reasoning do
  @moduledoc false

  alias ReqLLM.Message
  alias ReqLLM.Message.ContentPart
  alias ReqLLM.Message.ReasoningDetails

  @doc """
  Joins the pieces of a message's reasoning that a stream delivered one at a time. A streamed
  answer holds one `ReasoningDetails` for each chunk, often a word or two. Neighbouring pieces of
  plain text from the same provider and format become one. A piece with a signature, encrypted
  content or provider data is kept as it is, because the provider checks it when it's sent back.
  """
  @spec join(Message.t()) :: Message.t()
  def join(%Message{reasoning_details: [_first, _second | _rest] = details} = message) do
    joined =
      details
      |> Enum.reduce([], &add_piece/2)
      |> Enum.reverse()

    %{message | reasoning_details: joined}
  end

  def join(%Message{} = message), do: message

  @doc """
  Removes a message's reasoning: its `reasoning_details`, the provider's blocks that hold it, and its
  thinking parts, which some providers send in place of them. A message with nothing but thinking keeps its thinking parts,
  because some providers refuse a message with no content.
  """
  @spec drop(Message.t()) :: Message.t()
  def drop(%Message{} = message) do
    content = Enum.reject(message.content, &thinking?/1)
    dropped = %{message | reasoning_details: nil, content: keep_content(content, message)}
    WardrikCore.ContentBlocks.drop(dropped)
  end

  defp thinking?(%ContentPart{type: :thinking}), do: true
  defp thinking?(_part), do: false

  defp keep_content([], %Message{tool_calls: nil} = message), do: message.content
  defp keep_content([], %Message{tool_calls: []} = message), do: message.content
  defp keep_content(content, _message), do: content

  defp add_piece(piece, [last | rest] = joined) do
    if joinable?(last, piece),
      do: [%{last | text: last.text <> piece.text} | rest],
      else: [piece | joined]
  end

  defp add_piece(piece, []), do: [piece]

  defp joinable?(%ReasoningDetails{} = last, %ReasoningDetails{} = piece),
    do:
      plain?(last) and plain?(piece) and last.provider == piece.provider and
        last.format == piece.format

  defp joinable?(_last, _piece), do: false

  defp plain?(%ReasoningDetails{signature: nil, encrypted?: false, text: text} = details)
       when is_binary(text),
       do: details.provider_data in [nil, %{}]

  defp plain?(%ReasoningDetails{}), do: false
end
