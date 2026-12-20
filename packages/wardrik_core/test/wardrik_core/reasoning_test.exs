defmodule WardrikCore.ReasoningTest do
  use ExUnit.Case, async: true

  alias ReqLLM.Message.ReasoningDetails
  alias WardrikCore.Reasoning

  defp piece(text, fields \\ []),
    do:
      struct!(
        %ReasoningDetails{text: text, provider: :zai, format: "openai-reasoning-content-v1"},
        fields
      )

  defp answer(details), do: %{ReqLLM.Context.assistant("Done.") | reasoning_details: details}

  describe "join/1" do
    test "joins the streamed pieces of plain reasoning into one" do
      message = answer([piece("Look"), piece(" in"), piece(" Drive", index: 2)])

      assert %{reasoning_details: [%ReasoningDetails{text: "Look in Drive", index: 0}]} =
               Reasoning.join(message)
    end

    test "keeps a signed or encrypted piece, and pieces of another format, apart" do
      signed = piece("checked", signature: "sig")
      encrypted = piece(nil, encrypted?: true, signature: "opaque")
      other = piece(" b", format: "other")

      message = answer([piece("a"), signed, encrypted, piece("c"), piece("d"), other])

      assert %{reasoning_details: details} = Reasoning.join(message)
      assert [piece("a"), signed, encrypted, piece("cd"), other] == details
    end

    test "joins pieces with provider data kept apart" do
      raw = piece(" b", provider_data: %{"id" => "rs_1"})

      message = answer([piece("a"), raw])

      assert %{reasoning_details: [_, ^raw]} = Reasoning.join(message)
    end

    test "leaves a message without reasoning as it is" do
      message = ReqLLM.Context.user("hi")
      assert Reasoning.join(message) == message
    end
  end

  describe "drop/1" do
    alias ReqLLM.Message.ContentPart

    test "removes a message's reasoning details and thinking parts" do
      message = %{
        answer([piece("a")])
        | content: [ContentPart.thinking("Check the map."), ContentPart.text("Done.")]
      }

      assert %{reasoning_details: nil, content: [%ContentPart{type: :text, text: "Done."}]} =
               Reasoning.drop(message)
    end

    test "removes the thinking of a message that only calls tools" do
      call = ReqLLM.ToolCall.new("call_1", "run_lua", "{}")

      message = %{
        ReqLLM.Context.assistant("", tool_calls: [call])
        | content: [ContentPart.thinking("Sum it.")]
      }

      assert %{content: [], tool_calls: [_call]} = Reasoning.drop(message)
    end

    test "keeps the thinking of a message with nothing else" do
      message = %{ReqLLM.Context.assistant("") | content: [ContentPart.thinking("Hm.")]}

      assert %{content: [%ContentPart{type: :thinking}]} = Reasoning.drop(message)
    end
  end
end
