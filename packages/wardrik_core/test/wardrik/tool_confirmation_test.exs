defmodule Wardrik.Tool.ConfirmationTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.Resume
  alias Wardrik.Tool.Confirmation
  alias Wardrik.ToolCall

  setup do
    call = %ToolCall{id: "call_1", name: "refund", arguments: %{}}
    context = %{Context.new(model: "anthropic:claude-haiku-4-5") | step: {:tool_call, call}}
    %{context: context, call: call}
  end

  test "keeps its message and labels across a restart" do
    confirmation = Confirmation.new("Refund order A1?", labels: ["outside"])

    assert {:ok, ^confirmation} =
             confirmation
             |> Confirmation.dump()
             |> then(&Confirmation.load(1, &1))
  end

  test "a call is confirmed only by an approval of its own confirmation", %{context: context} do
    confirmation = Confirmation.new("Refund order A1?")

    refute Confirmation.confirmed?(context)

    for answer <- [:approve, {:approve, "Checked."}] do
      resume = %Resume{reason: confirmation, input: %{"call_1" => answer}}
      assert Confirmation.confirmed?(%{context | resume: resume})
    end

    denied = %Resume{reason: confirmation, input: %{"call_1" => {:deny, "No."}}}
    refute Confirmation.confirmed?(%{context | resume: denied})

    other = %Resume{reason: :in_doubt, input: %{"call_1" => :approve}}
    refute Confirmation.confirmed?(%{context | resume: other})
  end
end
