defmodule Wardrik.Policy.ReplayTest do
  use ExUnit.Case, async: true

  alias Wardrik.Policy
  alias Wardrik.Policy.Decision
  alias Wardrik.Policy.Recorded
  alias Wardrik.Policy.Replay
  alias Wardrik.Policy.Replay.Change

  @download "Does this command download anything?"
  @secrets "Does this command read secrets?"

  defp build_call(name, effect, fields \\ []) do
    decision = %Decision{effect: effect, cause: :rule}

    struct!(
      Recorded,
      [id: "c_#{name}", name: name, time: "2026-12-13T12:00:00Z", decision: decision] ++ fields
    )
  end

  defp build_judged(questions), do: Policy.new!(judge: [questions: questions])

  test "returns each call whose effect would change, and counts the rest" do
    calls = [build_call("shell__exec", :allow), build_call("web_search", :allow)]
    edited = Policy.new!([ask: ["shell/*"]], name: "coding")

    assert %Replay{
             changed: [%Change{recorded: %{name: "shell__exec"}, decision: %{effect: :ask}}],
             unchanged: 1,
             unanswered: []
           } = Policy.replay(edited, calls)
  end

  test "decides each call from what was recorded: its arguments, resources, annotations and labels" do
    edited =
      Policy.new!(
        deny: ["write_file(secrets/*)", "books/create_bill(amount >= 1000)"],
        allow_after: %{"outside" => ["web_search"]},
        default: [gated: :ask, else: :allow]
      )

    calls = [
      build_call("write_file", :allow, resources: ["secrets/key"]),
      build_call("books__create_bill", :allow, arguments: %{"amount" => 9400}),
      build_call("linear__create_issue", :allow, annotations: %{gated: true}, labels: ["outside"])
    ]

    assert %Replay{changed: changed, unchanged: 0} = Policy.replay(edited, calls)
    assert Enum.map(changed, & &1.decision.effect) == [:deny, :deny, :ask]
  end

  test "weighs the judge's recorded answers against the edited thresholds" do
    answers = %{@download => 0.4}
    call = build_call("shell__exec", :allow, answers: answers)

    lenient = build_judged([[question: @download, ask: 0.65]])
    strict = build_judged([[question: @download, ask: 0.3]])

    assert %Replay{unchanged: 1} = Policy.replay(lenient, [call])

    assert %Replay{changed: [%Change{decision: %{effect: :ask, cause: :judge}}]} =
             Policy.replay(strict, [call])
  end

  test "leaves a call unanswered when the judge would ask a question the log has no answer to" do
    call = build_call("shell__exec", :allow, answers: %{@download => 0.1})

    edited = build_judged([[question: @download, ask: 0.65], [question: @secrets, deny: 0.5]])

    assert %Replay{unanswered: [%Recorded{name: "shell__exec"}], unchanged: 0} =
             Policy.replay(edited, [call])
  end

  test "decides a call a rule refuses without the judge's answers" do
    call = build_call("shell__exec", :allow)
    judge = [questions: [[question: @secrets, deny: 0.5]]]
    edited = Policy.new!(deny: ["shell/*"], judge: judge)

    assert %Replay{changed: [%Change{decision: %{effect: :deny, cause: :rule}}], unanswered: []} =
             Policy.replay(edited, [call])
  end

  test "holds each call to every policy, so another policy's refusal still wins" do
    call = build_call("shell__exec", :deny)
    edited = Policy.new!(allow: ["shell/*"])
    boundary = Policy.new!(deny: ["shell/*"])

    assert %Replay{unchanged: 1} = Policy.replay([boundary, edited], [call])
  end
end
