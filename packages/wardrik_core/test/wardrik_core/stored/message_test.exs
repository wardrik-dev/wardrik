defmodule WardrikCore.Stored.MessageTest do
  use ExUnit.Case, async: true

  alias ReqLLM.Providers.Anthropic
  alias ReqLLM.StreamChunk
  alias WardrikCore.Stored.Message

  @blocks [
    %{"type" => "thinking", "thinking" => "Two greetings.", "signature" => "sig"},
    %{"type" => "text", "text" => "Hi"}
  ]

  defp answer do
    context = ReqLLM.Context.new([ReqLLM.Context.user("Say hi.")])

    chunks = [
      StreamChunk.text("Hi"),
      StreamChunk.meta(%{anthropic_content_blocks: @blocks})
    ]

    {:ok, response} =
      Anthropic.ResponseBuilder.build_buffered_response(chunks, %{},
        context: context,
        model: ReqLLM.model!("anthropic:claude-haiku-4-5")
      )

    response.message
  end

  defp store(message) do
    [message]
    |> Message.dump()
    |> JSON.encode!()
    |> JSON.decode!()
  end

  defp store_and_load(message) do
    [loaded] =
      message
      |> store()
      |> Message.load_messages()

    loaded
  end

  test "keeps the blocks of an answer with thinking, so they're sent back in their order" do
    message = answer()
    loaded = store_and_load(message)

    assert loaded == message
    assert %{messages: [%{content: @blocks}]} = encode(loaded)
  end

  test "stores the text of an answer with blocks once beside them" do
    [%{"metadata" => %{"other" => %{"$atom_keys" => stored}}}] = store(answer())

    assert Map.keys(stored) == ["anthropic_content_blocks"]
  end

  test "leaves out the blocks of an answer that changed since, as they aren't sent back" do
    message = answer()
    changed = %{message | content: [ReqLLM.Message.ContentPart.text("Hello")]}

    assert %{metadata: metadata} = store_and_load(changed)
    assert metadata == %{}
  end

  test "drops the blocks with the rest of a message's reasoning" do
    message = answer()

    assert %{metadata: metadata} = WardrikCore.Reasoning.drop(message)
    assert metadata == %{}
  end

  defp encode(message) do
    context = ReqLLM.Context.new([message])
    model = %{model: "claude-haiku-4-5"}
    Anthropic.Context.encode_request(context, model)
  end
end
