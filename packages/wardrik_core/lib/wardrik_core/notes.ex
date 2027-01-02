defmodule WardrikCore.Notes do
  @moduledoc false

  alias ReqLLM.Message
  alias ReqLLM.Message.ContentPart

  @heading "(The person's message ends here. The rest is background that the deployment adds to it. Nobody asked for it. Where it differs from earlier background, this is the current version.)"

  @doc """
  Puts the note `name` on the newest message from a person, unless the model already has `text`.

  A provider's cache holds the start of a prompt, up to the first change. A note that stays on the
  message that first showed it never changes what an earlier model call sent. So the note is added only
  when:

    1. No message shows a note of that name.
    2. The text changed, and a person's message is the newest, so no model call has sent it yet.
  """
  @spec place([Message.t()], String.t(), String.t()) :: [Message.t()]
  def place(messages, name, text) do
    shown =
      messages
      |> read()
      |> Map.get(name)

    newest_first = Enum.reverse(messages)
    if due?(shown, text, newest_first), do: add(newest_first, name, text), else: messages
  end

  @doc "Returns the newest text of each note that `messages` show, by name."
  @spec read([Message.t()]) :: %{optional(String.t()) => String.t()}
  def read(messages),
    do: Enum.reduce(messages, %{}, &Map.merge(&2, Map.get(&1.metadata, :notes, %{})))

  @doc "Returns the parts that show `message`'s notes to the model, after what the person wrote."
  @spec describe(Message.t()) :: [ContentPart.t()]
  def describe(%Message{metadata: %{notes: notes}}) when notes != %{} do
    text = Enum.map_join(notes, "\n\n", fn {_name, text} -> text end)
    [ContentPart.text(@heading <> "\n\n" <> text)]
  end

  def describe(_message), do: []

  defp due?(nil, _text, _newest_first), do: true
  defp due?(shown, text, [%{role: :user} | _earlier]), do: shown != text
  defp due?(_shown, _text, _newest_first), do: false

  defp add(newest_first, name, text) do
    {replies, asked} = Enum.split_while(newest_first, &(&1.role != :user))
    Enum.reverse(replies ++ put_first(asked, name, text))
  end

  defp put_first([], _name, _text), do: []

  defp put_first([%Message{metadata: metadata} = message | earlier], name, text) do
    notes =
      metadata
      |> Map.get(:notes, %{})
      |> Map.put(name, text)

    [%{message | metadata: Map.put(metadata, :notes, notes)} | earlier]
  end
end
