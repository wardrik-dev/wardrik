defmodule Wardrik.EventLog.Encoder.ValueTest do
  use ExUnit.Case, async: true

  alias ReqLLM.Message.ContentPart
  alias Wardrik.EventLog.Encoder.Value

  @defs WardrikProtocol.schema("defs")
  @message @defs
           |> get_in(["$defs", "message"])
           |> JSV.build!()

  defp encode(message) do
    encoded = Value.message(message)
    assert {:ok, _} = JSV.validate(encoded, @message)
    encoded
  end

  test "encodes each kind of part as OpenTelemetry tags it" do
    message = %ReqLLM.Message{
      role: :user,
      content: [
        ContentPart.text("Look at these."),
        ContentPart.thinking("Hm."),
        ContentPart.image_url("https://x.test/a.png"),
        ContentPart.video_url("https://x.test/a.mp4"),
        ContentPart.file_id("file_1", "application/pdf"),
        ContentPart.image("<bytes>", "image/png"),
        %ContentPart{type: :provider_block, metadata: %{}}
      ],
      metadata: %{id: "msg_1"}
    }

    assert %{
             "id" => "msg_1",
             "role" => "user",
             "parts" => [
               %{"type" => "text", "content" => "Look at these."},
               %{"type" => "reasoning", "content" => "Hm."},
               %{"type" => "uri", "modality" => "image", "uri" => "https://x.test/a.png"},
               %{"type" => "uri", "modality" => "video"},
               %{"type" => "file", "file_id" => "file_1", "mime_type" => "application/pdf"},
               %{"type" => "blob", "modality" => "image", "mime_type" => "image/png"}
             ]
           } = encode(message)
  end

  test "encodes a tool's answer under the call it answers, named for its tool" do
    answer = %ReqLLM.Message{
      role: :tool,
      tool_call_id: "c1",
      name: "echo",
      content: [ContentPart.text("hi")]
    }

    assert %{
             "role" => "tool",
             "name" => "echo",
             "parts" => [%{"type" => "tool_call_response", "id" => "c1", "response" => "hi"}]
           } = encode(answer)
  end

  test "encodes failures by a short type" do
    assert %{"type" => "error", "message" => "Not found"} = Value.error("Not found")
    assert %{"type" => "timeout", "message" => "timeout"} = Value.error(:timeout)
    assert %{"type" => "http", "message" => "HTTP 500"} = Value.error({:http, 500})

    assert %{"type" => "ArgumentError", "message" => "bad"} =
             Value.error(%ArgumentError{message: "bad"})
  end

  @tag :capture_log
  test "never prints a failure's reason as an Elixir term" do
    for reason <- [{"x", 1}, [1], {:park, %URI{host: "x.test"}}] do
      assert %{"message" => message} = Value.error(reason)
      assert message =~ "unknown reason"
    end
  end

  test "encodes any term as JSON" do
    uri = URI.parse("https://x.test")
    term = %{at: ~U[2026-10-22 12:00:00Z], uri: uri, tags: [:a, nil, true], pid: self(), n: 1}
    fields = Map.from_struct(uri)

    assert Value.json(term) == %{
             "at" => "2026-10-22T12:00:00Z",
             "uri" => Value.json(fields),
             "tags" => ["a", nil, true],
             "pid" => inspect(self()),
             "n" => 1
           }

    assert Value.json(%{1 => "one"}) == %{"1" => "one"}
    assert Value.principal(nil) == nil
  end

  describe "put_capped/3" do
    test "keeps a value under 64 KiB whole" do
      assert Value.put_capped(%{}, "arguments", %{amount: 9400}) == %{
               "arguments" => %{"amount" => 9400}
             }
    end

    test "cuts long strings until the value fits, and keeps its short fields" do
      arguments = %{"to" => "maria@acme.test", "body" => String.duplicate("a", 100_000)}

      assert %{"truncated" => true, "arguments" => %{"to" => "maria@acme.test", "body" => body}} =
               Value.put_capped(%{}, "arguments", arguments)

      assert byte_size(body) == 60 * 1024
    end

    test "cuts many long strings further, until all of them fit" do
      file = String.duplicate("a", 10_000)
      arguments = %{"files" => List.duplicate(file, 20)}

      assert %{"arguments" => %{"files" => files}} = Value.put_capped(%{}, "arguments", arguments)
      assert Enum.all?(files, &(byte_size(&1) == 2 * 1024))
    end

    test "cuts a string between characters, never inside one" do
      body = String.duplicate("é", 40_000)

      assert %{"arguments" => %{"body" => cut}} =
               Value.put_capped(%{}, "arguments", %{body: body})

      assert String.valid?(cut)
      assert byte_size(cut) == 60 * 1024
    end

    test "cuts the JSON text short when cutting strings isn't enough" do
      rows = Enum.to_list(1..20_000)

      assert %{"truncated" => true, "rows" => text} = Value.put_capped(%{}, "rows", rows)
      assert "[1,2,3," <> _rest = text
      assert byte_size(text) == 64 * 1024
    end
  end

  test "a tool's image has its type, not its data, and its text is kept" do
    image = ReqLLM.Message.ContentPart.image(<<137, "PNG", 0, 255>>, "image/png")
    text = ReqLLM.Message.ContentPart.text("The page.")

    assert Value.put_capped(%{}, "result", [text, image]) == %{
             "result" => [
               %{"type" => "text", "content" => "The page."},
               %{"type" => "blob", "modality" => "image", "mime_type" => "image/png"}
             ]
           }
  end
end
