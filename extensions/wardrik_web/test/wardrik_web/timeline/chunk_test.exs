defmodule WardrikWeb.Timeline.ChunkTest do
  use ExUnit.Case, async: true

  alias WardrikWeb.Timeline.Chunk

  @thinking %{"type" => "thinking", "text" => "Hm."}
  @answer %{"type" => "text", "text" => "Found it."}

  defp call(name, status), do: %{"type" => "tool", "name" => name, "status" => status}

  defp list_types(chunks),
    do: Enum.map(chunks, fn chunk -> Enum.map(chunk, fn {step, _index} -> step["type"] end) end)

  defp describe_all(steps) do
    steps
    |> Chunk.list()
    |> Enum.map(&Chunk.describe/1)
  end

  test "folds neighbouring work between the pieces of the answer" do
    steps = [@thinking, call("search", "ok"), @answer, call("save", "running"), @answer]

    assert steps
           |> Chunk.list()
           |> list_types() == [["thinking", "tool"], ["text"], ["tool"], ["text"]]

    assert Chunk.list([]) == []
  end

  test "keeps what a person must see out of the fold" do
    drawn =
      "show"
      |> call("ok")
      |> Map.put("drawn", [%{"id" => "s", "messages" => []}])

    sign_in =
      "server_save"
      |> call("ok")
      |> Map.put("result", %{"authorization" => %{"url" => "https://a.b"}})

    secret =
      "secret_request"
      |> call("ok")
      |> Map.put("result", %{"secret" => %{"name" => "TOKEN"}})

    rejected = %{"type" => "decision", "decision" => "rejected", "name" => "save", "by" => nil}

    for alone <- [
          call("search", "error"),
          call("search", "denied"),
          drawn,
          sign_in,
          secret,
          rejected
        ] do
      assert [[_before], [{^alone, 1}], [_after]] =
               Chunk.list([call("a", "ok"), alone, call("b", "ok")])
    end
  end

  test "says what the work was" do
    approved = %{
      "type" => "decision",
      "decision" => "approved",
      "name" => "github__search",
      "by" => %{"name" => "Ana"}
    }

    task = %{"type" => "subagent", "name" => nil, "status" => "ok"}

    assert describe_all([@thinking]) == ["Thinking"]
    assert describe_all([approved]) == ["Ana approved github/search."]
    assert describe_all([call("github__search", "running")]) == ["Using github/search"]
    assert describe_all([@thinking, call("a", "ok"), call("b", "running")]) == ["Used a"]
    assert describe_all([call("a", "ok"), call("a", "ok")]) == ["Used a 2 times"]
    assert describe_all([call("a", "ok"), task]) == ["Used 2 tools: a, a delegate"]
    assert describe_all([call("a", "error")]) == ["a failed"]
    assert describe_all([call("a", "denied")]) == ["a was denied"]

    assert ~w(a b c d e)
           |> Enum.map(&call(&1, "ok"))
           |> describe_all() == ["Used 5 tools: a, b, c and 2 more"]
  end

  test "joins the answer as the model wrote it" do
    assert Chunk.join_answer([@answer, @thinking, @answer]) == "Found it.\n\nFound it."
    assert Chunk.join_answer([@thinking]) == ""
  end
end
