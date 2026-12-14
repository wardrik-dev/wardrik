defmodule Wardrik.PolicyReplayTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  alias Wardrik.ToolCall
  alias WardrikCore.Event
  alias WardrikCore.Span

  @model "anthropic:claude-haiku-4-5"

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    name = :"wardrik #{context.test}"

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, name},
        name: name,
        store: store,
        deployment: "test",
        policies: %{"coding" => [deny: ["shell/*"]]}
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    scope = owner(wardrik)
    {:ok, _agent} = Wardrik.Agent.define(scope, "acme/coder", model: @model, policy: "coding")
    %{scope: scope, events: Wardrik.events(wardrik)}
  end

  defp decide(events, id, name, decision) do
    event = %Event{
      name: [:wardrik, :tool_call, :decided],
      time: DateTime.utc_now(),
      metadata: %{
        agent_id: "acme/coder",
        span: Span.root(),
        call: %ToolCall{id: id, name: name, arguments: %{}},
        resources: [],
        annotations: %{},
        labels: [],
        decision: decision
      }
    }

    :ok = Wardrik.EventLog.handle_event(event, events)
  end

  test "replays the agent's recorded calls with an edited policy", %{scope: scope, events: events} do
    decide(events, "c1", "shell__exec", %{
      effect: :deny,
      cause: :rule,
      rule: "shell/*",
      policy: "coding"
    })

    decide(events, "c2", "web_search", %{effect: :allow, cause: :no_rule, policy: "coding"})

    input = %{"agent" => "acme/coder", "name" => "coding", "policy" => %{"ask" => ["shell/*"]}}

    assert %{
             "changed" => [
               %{
                 "tool" => "shell__exec",
                 "call_id" => "c1",
                 "decision" => %{"effect" => "deny", "rule" => "shell/*"},
                 "replayed" => %{"effect" => "ask", "rule" => "shell/*", "policy" => "coding"},
                 "truncated" => false
               }
             ],
             "unchanged" => 1,
             "unanswered" => [],
             "skipped" => 0
           } = run!(scope, "agent.policy_replay", input)

    assert {:ok, %Wardrik.PolicyReplay{changed: [%{replayed: %{effect: :ask}}], unchanged: 1}} =
             Wardrik.Agent.policy_replay(scope, "acme/coder", %{
               "name" => "coding",
               "policy" => %{"ask" => ["shell/*"]}
             })
  end

  test "refuses a policy the agent's definition doesn't name, or one that doesn't read", %{
    scope: scope
  } do
    other = %{"agent" => "acme/coder", "name" => "careful", "policy" => %{}}
    broken = %{"agent" => "acme/coder", "name" => "coding", "policy" => %{"ask" => "shell/*"}}

    assert {:error,
            %Wardrik.Error{
              type: :invalid_request,
              message: "The agent's definition doesn't name the policy careful."
            }} =
             Wardrik.run(scope, "agent.policy_replay", other)

    assert {:error,
            %Wardrik.Error{type: :invalid_request, message: "The policy doesn't read: " <> _why}} =
             Wardrik.run(scope, "agent.policy_replay", broken)
  end
end
