defmodule Wardrik.OwnerPoliciesTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Authorizer.Request
  alias Wardrik.Operations.Policies
  alias Wardrik.Principal

  @model "anthropic:claude-haiku-4-5"

  # Gives each agent the policies Ana reaches.
  defmodule Reach do
    @behaviour Wardrik.Resolver

    @impl Wardrik.Resolver
    def resolve(_request, name) do
      ana = %Principal{id: "ana"}

      policies =
        name
        |> Wardrik.Instance.fetch!()
        |> Policies.list_reached(ana)

      {:ok, %Wardrik.Resolved{principal: ana, policies: policies}}
    end
  end

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    name = :"wardrik #{context.test}"

    # Anyone may use the deployment's policies, Ana acme's too, and nobody globex's.
    decide = fn
      %Request{action: "policy.use", resource: {_, "deployment"}} -> :ok
      %Request{action: "policy.use", principal: %{id: "ana"}, resource: {_, "acme"}} -> :ok
      %Request{action: "policy.use"} -> {:error, :forbidden}
      %Request{action: "agent.read", resource: {:agent, "acme/hidden"}} -> {:error, :forbidden}
      _request -> :ok
    end

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Authorizer, test: self(), decide: decide},
        endpoints: endpoints,
        capabilities: [tools: Wardrik.Test.Tools],
        resolver: {Reach, name},
        name: name,
        store: store,
        policies: %{"careful" => [ask: ["echo"]]}
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    events = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(events, :all)
    %{fake: fake, wardrik: wardrik, scope: owner(wardrik)}
  end

  defp put(scope, owner, name, fields),
    do: Wardrik.Policies.put(scope, owner: owner, name: name, policy: fields)

  test "saves, lists, checks and removes an owner's policies, and lists the deployment's", %{
    scope: scope
  } do
    assert {:ok, %Wardrik.PolicyEntry{name: "coding", source: :runtime}} =
             put(scope, "acme", "coding", %{"ask" => ["shell/*"]})

    assert {:ok, %Wardrik.PolicyEntry{policy: %{"deny" => ["shell/*"]}}} =
             put(scope, "acme", "coding", %{"deny" => ["shell/*"]})

    assert {:ok, [%Wardrik.PolicyEntry{name: "coding", policy: %{"deny" => ["shell/*"]}}]} =
             Wardrik.Policies.list(scope, "acme")

    assert {:ok,
            [%Wardrik.PolicyEntry{name: "careful", source: :config, policy: %{"ask" => ["echo"]}}]} =
             Wardrik.Policies.list(scope, "deployment")

    assert {:error,
            %Wardrik.Error{type: :invalid_request, message: "The policy doesn't read: " <> _}} =
             put(scope, "acme", "broken", %{"ask" => "shell/*"})

    assert {:ok, %Wardrik.PolicyCheck{valid: true}} =
             Wardrik.Policies.check(scope,
               owner: "acme",
               name: "coding",
               policy: %{"ask" => ["echo"]}
             )

    assert {:ok, %Wardrik.PolicyCheck{valid: false, problem: "The policy doesn't read: " <> _}} =
             Wardrik.Policies.check(scope, owner: "acme", name: "coding", policy: %{"nope" => []})

    assert {:ok, %Wardrik.PolicyEntry{name: "coding"}} =
             Wardrik.Policies.remove(scope, owner: "acme", name: "coding")

    assert {:error, %Wardrik.Error{type: :not_found, message: "acme has no policy coding."}} =
             Wardrik.Policies.remove(scope, owner: "acme", name: "coding")
  end

  test "keeps the deployment's names for its own policies, and says how to save an edit", %{
    scope: scope
  } do
    for owner <- ["acme", "deployment"] do
      assert {:error, %Wardrik.Error{type: :conflict, message: message}} =
               put(scope, owner, "careful", %{"ask" => ["shell/*"]})

      assert message =~ "use a new name, such as careful-2, and set policy: careful-2"
    end

    assert {:ok,
            %Wardrik.PolicyCheck{
              valid: false,
              problem: "careful comes from the deployment's configuration" <> _
            }} =
             Wardrik.Policies.check(scope,
               owner: "acme",
               name: "careful",
               policy: %{"ask" => ["echo"]}
             )

    assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
             Wardrik.Policies.remove(scope, owner: "deployment", name: "careful")

    assert message =~ "To remove it, delete its file and reload."
  end

  test "an agent reaches its owner's policy, or one another owner lets it use", %{
    wardrik: wardrik,
    scope: scope
  } do
    {:ok, _acme} = put(scope, "acme", "coding", %{"ask" => ["shell/*"]})
    {:ok, _globex} = put(scope, "globex", "coding", %{"allow" => ["*"]})
    {:ok, _ana} = put(scope, "ana", "writing", %{"deny" => ["shell/*"]})
    {:ok, _secret} = put(scope, "globex", "secret", %{"allow" => ["*"]})

    reached = Policies.list_reached(wardrik, %Principal{id: "ana"})
    assert %{"coding" => %Wardrik.Policy{name: "coding"}, "writing" => _} = reached
    refute Map.has_key?(reached, "secret")
    assert {:ask, _because} = Wardrik.Policy.decide(reached["coding"], "shell__exec", [])
  end

  test "lists the agents that use each policy, of those the caller may see", %{scope: scope} do
    {:ok, _acme} = put(scope, "acme", "coding", %{"ask" => ["shell/*"]})
    {:ok, _globex} = put(scope, "globex", "coding", %{"allow" => ["*"]})
    define = &Wardrik.Agent.define(scope, &1, model: @model, tools: ["tools"], policy: &2)
    {:ok, _coder} = define.("acme/coder", "coding")
    {:ok, _hidden} = define.("acme/hidden", "coding")
    {:ok, _helper} = define.("acme/helper", "careful")

    coder = %{"id" => "acme/coder", "name" => "acme/coder"}
    assert {:ok, [%Wardrik.PolicyEntry{agents: [^coder]}]} = Wardrik.Policies.list(scope, "acme")
    assert {:ok, [%Wardrik.PolicyEntry{agents: []}]} = Wardrik.Policies.list(scope, "globex")

    helper = %{"id" => "acme/helper", "name" => "acme/helper"}

    assert {:ok, [%Wardrik.PolicyEntry{name: "careful", agents: [^helper]}]} =
             Wardrik.Policies.list(scope, "deployment")
  end

  test "holds the agents that name a policy to each save, and won't remove one they're held to",
       %{
         fake: fake,
         scope: scope
       } do
    define = &Wardrik.Agent.define(scope, "acme/coder", [model: @model, tools: ["tools"]] ++ &1)

    assert {:error, %Wardrik.Error{message: "There's no policy coding here."}} =
             define.(policy: "coding")

    {:ok, _saved} = put(scope, "acme", "coding", %{"ask" => ["echo"]})
    {:ok, _agent} = define.(policy: "coding")
    assert decide_echo(fake, scope, "call_1") == "ask"
    until("wardrik.run.interrupted")
    {:ok, [_denied]} = Wardrik.Agent.deny(scope, agent: "acme/coder", interrupt: "call_1")
    until("wardrik.run.completed")

    {:ok, _saved} = put(scope, "acme", "coding", %{"deny" => ["echo"]})
    assert decide_echo(fake, scope, "call_2") == "deny"
    until("wardrik.run.completed")

    assert {:error, %Wardrik.Error{type: :conflict, message: message}} =
             Wardrik.Policies.remove(scope, owner: "acme", name: "coding")

    assert message ==
             "acme/coder uses coding. Change acme/coder's definition to name another policy, " <>
               "then remove coding."

    {:ok, _agent} = define.([])
    assert {:ok, _removed} = Wardrik.Policies.remove(scope, owner: "acme", name: "coding")
  end

  # What the agent's policies decide about its next call to echo.
  defp decide_echo(fake, scope, id) do
    Wardrik.Testing.Model.answer(fake, [
      calling([call(id, "echo", %{"text" => "hi"})]),
      answer("Done.")
    ])

    Wardrik.Agent.ask(scope, "acme/coder", "Echo hi")
    %{"data" => %{"decision" => %{"effect" => effect}}} = until("wardrik.tool_call.decided")
    effect
  end
end
