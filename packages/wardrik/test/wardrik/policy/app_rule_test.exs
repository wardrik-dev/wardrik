defmodule Wardrik.Policy.AppRuleTest do
  use ExUnit.Case, async: true

  alias Wardrik.Policy.AppRule
  alias Wardrik.Policy.Decision
  alias Wardrik.Policy.Origin

  defmodule Answer do
    @behaviour Wardrik.Policy.AppRule

    @impl Wardrik.Policy.AppRule
    def decide(request, opts) do
      send(opts[:test], {:asked, request, opts[:timeout]})
      opts[:answer]
    end
  end

  @origin %Origin{
    call: "call_1",
    agent: "acme/triage",
    conversation: "c1",
    run: "4bf92f3577b34da6a3ce929d0e0e4736",
    principal: %Wardrik.Principal{id: "acme/@maria"}
  }

  defp policy(fields, answer) do
    fields
    |> Wardrik.Policy.new!(name: "shop")
    |> Wardrik.Policy.answer_app_rules({Answer, test: self(), answer: answer})
  end

  defp refunds(settings \\ []), do: %{refunds: Keyword.merge([tools: ["stripe/*"]], settings)}

  defp explain(policy, opts \\ []) do
    opts = Keyword.merge([arguments: %{"amount" => 12_000}, origin: @origin], opts)
    Wardrik.Policy.explain(policy, "stripe__create_refund", opts)
  end

  test "sends the app rule the call, where it comes from, and its timeout" do
    policy = policy([app_rules: refunds(timeout: 2)], {:ok, :allow})
    explain(policy, labels: ["web"])

    assert_received {:asked, request, 2000}

    assert AppRule.Request.to_json(request) == %{
             "app_rule" => "refunds",
             "call" => %{
               "id" => "call_1",
               "name" => "stripe/create_refund",
               "arguments" => %{"amount" => 12_000}
             },
             "agent" => "acme/triage",
             "conversation" => "c1",
             "run" => "4bf92f3577b34da6a3ce929d0e0e4736",
             "principal" => %{"id" => "acme/@maria"},
             "labels" => ["web"]
           }
  end

  test "decides with the app rule's name as the rule, and the strictest decision wins" do
    assert %Decision{effect: :ask, cause: :rule, app_rule: "refunds", policy: "shop"} =
             explain(policy([app_rules: refunds()], {:ok, {:ask, "Over $100."}}))

    assert %Decision{effect: :deny, message: "Finance only.", app_rule: "refunds"} =
             explain(
               policy(
                 [allow: ["stripe/*"], app_rules: refunds()],
                 {:ok, {:deny, "Finance only."}}
               )
             )
  end

  test "isn't asked about a call that an entry denies" do
    assert %Decision{effect: :deny, rule: "stripe/*", app_rule: nil} =
             explain(policy([deny: ["stripe/*"], app_rules: refunds()], {:ok, :allow}))

    refute_received {:asked, _request, _timeout}
  end

  test "its allow decides only a call that no entry names" do
    assert %Decision{effect: :allow, cause: :rule, app_rule: "refunds"} =
             explain(policy([default: :ask, app_rules: refunds()], {:ok, :allow}))

    assert %Decision{effect: :ask, rule: "stripe/*", app_rule: nil} =
             explain(policy([ask: ["stripe/*"], app_rules: refunds()], {:ok, :allow}))
  end

  test "its allow doesn't count once the run has read content from outside" do
    policy = policy([default: :ask, app_rules: refunds()], {:ok, :allow})

    assert %Decision{effect: :ask, cause: :no_rule} = explain(policy, labels: ["outside"])
  end

  test "decides only the tools it names, and only for a call with an origin" do
    policy = policy([app_rules: refunds()], {:ok, {:deny, "No."}})

    assert %Decision{effect: :allow} =
             Wardrik.Policy.explain(policy, "books__pay", origin: @origin)

    assert %Decision{effect: :allow} = Wardrik.Policy.explain(policy, "stripe__create_refund")
    refute_received {:asked, _request, _timeout}
  end

  test "applies on_failure when it can't answer" do
    failed = {:error, "it didn't answer within 2000 milliseconds"}

    assert %Decision{effect: :ask, message: message, app_rule: "refunds"} =
             explain(policy([app_rules: refunds()], failed))

    assert message ==
             "The app rule refunds couldn't answer (it didn't answer within 2000 milliseconds), " <>
               "so a person decides."

    assert %Decision{effect: :deny, message: "The app rule refunds couldn't answer" <> _rest} =
             explain(policy([app_rules: refunds(on_failure: :deny)], failed))

    assert %Decision{effect: :allow, app_rule: "refunds"} =
             explain(policy([default: :ask, app_rules: refunds(on_failure: :allow)], failed))

    assert %Decision{effect: :ask, cause: :no_rule} =
             explain(policy([default: :ask, app_rules: refunds(on_failure: :allow)], failed),
               labels: ["outside"]
             )
  end

  test "asks a person in a policy that nothing answers app rules for" do
    policy = Wardrik.Policy.new!(app_rules: refunds())

    assert %Decision{effect: :ask, message: message} = explain(policy)
    assert message =~ "nothing answers app rules here"
  end

  test "is held to the strictest decision across policies" do
    allowing = policy([default: :ask, app_rules: refunds()], {:ok, :allow})
    asking = Wardrik.Policy.new!(ask: ["stripe/*"])

    assert %Decision{effect: :ask, rule: "stripe/*"} = explain([allowing, asking])
  end

  test "reads app rules from a policy file, and writes them back" do
    fields = %{
      "app_rules" => %{
        "refunds" => %{"tools" => ["stripe/*"], "timeout" => 2, "on_failure" => "deny"},
        "payouts" => nil
      }
    }

    {:ok, policy} = Wardrik.Policy.decode(fields)

    assert [
             %AppRule{name: "payouts", tools: ["*"], timeout: 5000, on_failure: :ask},
             %AppRule{name: "refunds", tools: ["stripe/*"], timeout: 2000, on_failure: :deny}
           ] = policy.app_rules

    assert {:ok, ^policy} =
             policy
             |> Wardrik.Policy.to_json()
             |> Wardrik.Policy.decode()
  end

  test "says what to fix in app rules that don't read" do
    for {rules, error} <- [
          {["refunds"], "app_rules is a map of each app rule's name to its settings"},
          {%{"refunds" => %{"tool" => []}}, "tool is not a setting of an app rule"},
          {%{"refunds" => %{"tools" => []}}, "the tools of the app rule refunds are a list"},
          {%{"refunds" => %{"timeout" => 0}}, "the timeout of the app rule refunds is a number"},
          {%{"refunds" => %{"on_failure" => "maybe"}}, "on_failure is one of allow, ask, deny"}
        ] do
      assert {:error, message} = Wardrik.Policy.decode(%{"app_rules" => rules})
      assert message =~ error
    end
  end

  test "reads an app rule's answer, and says when it doesn't read" do
    assert {:ok, :allow} = AppRule.Request.read_decision(%{"effect" => "allow"})

    assert {:ok, {:ask, "Why?"}} =
             AppRule.Request.read_decision(%{"effect" => "ask", "message" => "Why?"})

    assert {:ok, {:deny, "An app rule refused this call."}} =
             AppRule.Request.read_decision(%{"effect" => "deny"})

    assert {:error, _reason} = AppRule.Request.read_decision(%{"effect" => "maybe"})
    assert {:error, _reason} = AppRule.Request.read_decision("allow")
  end
end
