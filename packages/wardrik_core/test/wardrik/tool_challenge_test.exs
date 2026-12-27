defmodule Wardrik.Tool.ChallengeTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.Resume
  alias Wardrik.Tool.Challenge
  alias Wardrik.Tool.Confirmation
  alias Wardrik.ToolCall

  setup do
    call = %ToolCall{id: "call_1", name: "wipe", arguments: %{}}
    context = %{Context.new(model: "anthropic:claude-haiku-4-5") | step: {:tool_call, call}}
    %{context: context, call: call}
  end

  test "keeps its message, phrase and labels across a restart" do
    challenge = Challenge.new("Delete every subscriber?", "DO IT!", labels: ["outside"])

    assert {:ok, ^challenge} =
             challenge
             |> Challenge.dump()
             |> then(&Challenge.load(1, &1))
  end

  test "a call is confirmed only by an approval of its own challenge", %{context: context} do
    challenge = Challenge.new("Delete every subscriber?", "DO IT!")

    refute Challenge.confirmed?(context)

    approved = %Resume{reason: challenge, input: %{"call_1" => :approve}}
    assert Challenge.confirmed?(%{context | resume: approved})
    refute Confirmation.confirmed?(%{context | resume: approved})

    denied = %Resume{reason: challenge, input: %{"call_1" => {:deny, "No."}}}
    refute Challenge.confirmed?(%{context | resume: denied})
  end

  test "an unanswered challenge parks again, and a denial fails the call", %{
    context: context,
    call: call
  } do
    challenge = Challenge.new("Delete every subscriber?", "DO IT!")
    unanswered = %{context | resume: %Resume{reason: challenge, input: %{}}}
    denied = %{context | resume: %Resume{reason: challenge, input: %{"call_1" => {:deny, "No."}}}}

    assert {:park, ^challenge} = Challenge.check(unanswered, call)
    assert {:error, "No."} = Challenge.check(denied, call)
    assert :run = Challenge.check(context, call)
  end
end
