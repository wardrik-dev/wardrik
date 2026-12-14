defmodule Wardrik.DecisionLogTest do
  use ExUnit.Case, async: true

  alias Wardrik.DecisionLog
  alias Wardrik.EventLog.CloudEvent
  alias Wardrik.EventLog.View
  alias Wardrik.Policy.Decision
  alias Wardrik.Policy.Record
  alias WardrikCore.Span

  @question "Does this command download anything?"

  defp event(type, data, span) do
    CloudEvent.new(type,
      subject: "agents/agt_1",
      data: data,
      deployment: "test",
      log: {"agt_1", nil},
      time: ~U[2026-12-13 12:00:00Z],
      span: span
    )
  end

  defp build_decided(id, span, extra \\ %{}) do
    data =
      Map.merge(
        %{
          "tool" => %{
            "name" => "shell__exec",
            "call" => %{"id" => id, "arguments" => %{"command" => "ls"}}
          },
          "decision" => %{
            "effect" => "allow",
            "cause" => "rule",
            "rule" => "shell/*",
            "policy" => "coding"
          },
          "resources" => ["/tmp"],
          "annotations" => %{"gated" => true},
          "labels" => ["outside"]
        },
        extra
      )

    event("tool_call.decided", data, span)
  end

  test "reads each decided call with what it was decided on, newest first" do
    first = Span.root()
    second = Span.root()

    decisions = View.fold([build_decided("c1", first), build_decided("c2", second)], DecisionLog)

    assert %DecisionLog{calls: [%Record{id: "c2"}, %Record{} = call], skipped: 0} =
             decisions

    assert %Record{
             id: "c1",
             name: "shell__exec",
             arguments: %{"command" => "ls"},
             resources: ["/tmp"],
             annotations: %{gated: true},
             labels: ["outside"],
             decision: %Decision{effect: :allow, cause: :rule, rule: "shell/*", policy: "coding"},
             truncated: false
           } = call
  end

  test "joins the judge's answers to the call it judged" do
    call = Span.root()
    judged = Span.child(call)

    evaluation =
      event(
        "evaluation.completed",
        %{
          "model" => "typesafe:jev-latest",
          "status" => "ok",
          "duration_ms" => 90,
          "answers" => %{"q0" => 0.4},
          "questions" => %{"q0" => @question}
        },
        judged
      )

    assert %DecisionLog{calls: [%Record{answers: %{@question => 0.4}}], answers: answers} =
             View.fold([evaluation, build_decided("c1", call)], DecisionLog)

    assert answers == %{}
  end

  test "counts calls recorded without what they were decided on, and keeps the newest up to :limit" do
    old =
      event(
        "tool_call.decided",
        %{
          "tool" => %{"name" => "x", "call" => %{"id" => "c0"}},
          "decision" => %{"effect" => "allow", "cause" => "no_rule"}
        },
        Span.root()
      )

    events = [old | for(n <- 1..3, do: build_decided("c#{n}", Span.root()))]

    assert %DecisionLog{calls: [%{id: "c3"}, %{id: "c2"}], skipped: 1} =
             View.fold(events, DecisionLog, limit: 2)
  end

  test "reads arguments the log cut to text as none, and says they were cut" do
    cut = %{
      "tool" => %{
        "name" => "write",
        "call" => %{"id" => "c1", "arguments" => "{\"text\":\"aaa", "truncated" => true}
      }
    }

    assert %DecisionLog{calls: [%Record{arguments: %{}, truncated: true}]} =
             View.fold([build_decided("c1", Span.root(), cut)], DecisionLog)
  end
end
