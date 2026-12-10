defmodule Wardrik.CeilingTest do
  use ExUnit.Case, async: true

  alias Wardrik.Ceiling.Ask
  alias Wardrik.Context

  defmodule Tally do
    @behaviour Wardrik.Ceiling

    @impl true
    def check(_context, %{test: test, check: check}) do
      send(test, :checked)
      check
    end

    @impl true
    def record(%Wardrik.Ceiling.Spent{amounts: amounts}, %{test: test}) do
      send(test, {:recorded, amounts})
      :ok
    end

    @impl true
    def approve(%Wardrik.Ceiling.Approval{note: note, by: by}, %{test: test, approve: approve}) do
      send(test, {:approved, note, by})
      approve
    end
  end

  setup context do
    agent_id = "ceiling-#{System.unique_integer([:positive])}"
    test = self()

    :telemetry.attach(
      agent_id,
      [:wardrik, :interrupt, :resolved],
      fn _name, _measurements, metadata, _config ->
        if metadata.agent_id == agent_id, do: send(test, {:resolved, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(agent_id) end)

    opts = %{
      test: test,
      check: Map.get(context, :check, :allow),
      approve: Map.get(context, :approve, :ok)
    }

    %{
      context:
        Context.new(
          agent_id: agent_id,
          span: WardrikCore.Span.root(),
          middleware: [{Wardrik.Ceiling, {Tally, opts}}]
        )
    }
  end

  test "a model call the ceiling allows runs, and what it spent is recorded", %{context: context} do
    assert {:ok, _context} = generate(context, input_tokens: 10, usd: 0.5)

    assert_received :checked
    assert_received {:recorded, %{input_tokens: 10, usd: 0.5}}
  end

  test "a call that spent nothing isn't recorded", %{context: context} do
    assert {:ok, _context} = generate(context, [])
    refute_received {:recorded, _spent}
  end

  test "a tool call's spending is recorded, but a subagent's own calls aren't",
       %{context: context} do
    call = %Wardrik.ToolCall{id: "1", name: "ask_helper", arguments: %{}}

    assert {:ok, _context} =
             Context.run(context, {:tool_call, call}, fn context ->
               {:ok, %{Context.measure(context, :usd, 0.25) | response: {:ok, "done"}}}
             end)

    assert_received {:recorded, %{usd: 0.25}}
    refute_received :checked

    assert {:ok, _context} = generate(%{context | subagent: "helper"}, usd: 0.1)
    refute_received {:recorded, _spent}
  end

  @tag check: {:deny, "The team is out of money."}
  test "a denied model call ends the turn with the ceiling's message", %{context: context} do
    assert {:error, "The team is out of money."} = generate(context, usd: 0.5)
    refute_received {:recorded, _spent}
  end

  @tag check: {:ask, "Allow $20 more?"}
  test "asking parks the model call until someone answers", %{context: context} do
    assert {:park, %Ask{interrupt: "ceiling_approval", message: "Allow $20 more?"}, _context} =
             generate(context, usd: 0.5)
  end

  @tag check: {:ask, "Allow $20 more?"}
  test "an approval reaches the ceiling, then the call runs and is recorded",
       %{context: context} do
    assert {:ok, _context} =
             context
             |> answer({:approve, "Fine this once."}, %{by: "user:maria"})
             |> generate(usd: 0.5)

    assert_received {:approved, "Fine this once.", "user:maria"}
    refute_received :checked
    assert_received {:recorded, %{usd: 0.5}}

    assert_received {:resolved,
                     %{
                       interrupt: %{id: "model"},
                       decision: "approved",
                       note: "Fine this once.",
                       resolved_by: "user:maria"
                     }}
  end

  @tag check: {:ask, "Allow $20 more?"}, approve: {:error, "Only an owner may approve this."}
  test "the ceiling may refuse an approval", %{context: context} do
    assert {:error, "Only an owner may approve this."} =
             context
             |> answer(:approve, %{by: "user:sam"})
             |> generate(usd: 0.5)

    assert_received {:resolved,
                     %{decision: "rejected", reason: "Only an owner may approve this."}}
  end

  @tag check: {:ask, "Allow $20 more?"}
  test "a rejection ends the turn without reaching the ceiling", %{context: context} do
    assert {:error, "Not this month."} =
             context
             |> answer({:deny, "Not this month."}, %{by: "user:maria"})
             |> generate(usd: 0.5)

    refute_received {:approved, _note, _by}

    assert_received {:resolved,
                     %{decision: "rejected", reason: "Not this month.", resolved_by: "user:maria"}}
  end

  @tag check: {:ask, "Allow $20 more?"}
  test "an expired wait is recorded as expired", %{context: context} do
    assert {:error, "Nobody answered."} =
             context
             |> answer({:deny, "Nobody answered."}, %{expired: true})
             |> generate(usd: 0.5)

    assert_received {:resolved, %{decision: "expired", reason: "Nobody answered."}}
  end

  defp generate(context, spent) do
    Context.run(context, :generate, fn context ->
      {:ok,
       Enum.reduce(spent, context, fn {key, amount}, c -> Context.measure(c, key, amount) end)}
    end)
  end

  defp answer(context, answer, metadata),
    do: %{
      context
      | resume: %Wardrik.Resume{
          reason: %Ask{message: "Allow $20 more?"},
          input: %{"model" => answer},
          metadata: metadata
        }
    }
end
