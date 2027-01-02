defmodule WardrikCore.NotesTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias WardrikCore.Notes

  defp place(messages, text) do
    context = Context.new(agent_id: "a")

    %{context | messages: messages}
    |> Context.put_note("weather", text)
    |> Map.fetch!(:messages)
  end

  defp list_notes(messages), do: Enum.map(messages, & &1.metadata[:notes]["weather"])

  test "shows a note once, and again with the next message after its text changes" do
    ask = ReqLLM.Context.user("Hi.")
    reply = ReqLLM.Context.assistant("Hello.")

    first = place([ask], "Rain.")
    assert list_notes(first) == ["Rain."]

    same = place(first ++ [reply, ask], "Rain.")
    assert list_notes(same) == ["Rain.", nil, nil]

    changed = place(same ++ [reply, ask], "Sun.")
    assert list_notes(changed) == ["Rain.", nil, nil, nil, "Sun."]
    assert Context.read_notes(changed) == %{"weather" => "Sun."}
  end

  test "leaves what a turn already sent as it was" do
    sent = place([ReqLLM.Context.user("Hi.")], "Rain.")
    later = sent ++ [ReqLLM.Context.assistant("Looking.")]
    assert place(later, "Sun.") == later
  end

  test "shows a note again when the message that showed it is gone" do
    ask = ReqLLM.Context.user("Hi.")
    reply = ReqLLM.Context.assistant("Looking.")
    assert list_notes(place([ask, reply], "Rain.")) == ["Rain.", nil]
    assert place([reply], "Rain.") == [reply]
  end

  test "describes a message's notes to the model, and leaves the message's text alone" do
    [message] = place([ReqLLM.Context.user("Hi.")], "Rain.")
    assert [%{text: "Hi."}] = message.content
    assert [%{text: text}] = Notes.describe(message)
    assert text =~ "The person's message ends here."
    assert text =~ "\n\nRain."
  end
end
