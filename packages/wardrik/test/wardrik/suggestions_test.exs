defmodule Wardrik.SuggestionsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  alias Wardrik.Authorizer.Request
  alias Wardrik.Principal

  @owner "acme/@maria"

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    decide = fn
      %Request{resource: {:workflow, "locked"}} -> {:error, :forbidden}
      _request -> :ok
    end

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Authorizer, test: self(), decide: decide},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        vault_keys: [Wardrik.Vault.generate_key()],
        open_suggestions: 2
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{wardrik: wardrik, scope: owner(wardrik)}
  end

  defp save_workflow(owner, name) do
    %{
      "operation" => "workflows.put",
      "input" => %{
        "owner" => owner,
        "name" => name,
        "workflow" => %{
          "jobs" => %{"hello" => %{"runs-on" => "box", "steps" => [%{"run" => "echo hello"}]}}
        }
      }
    }
  end

  defp suggestion(steps) do
    %{
      "title" => "Say hello every morning.",
      "reason" => "You asked for a greeting three times this week.",
      "steps" => steps
    }
  end

  defp input(name, steps) do
    steps
    |> suggestion()
    |> Map.merge(%{"owner" => @owner, "name" => name})
  end

  defp put(scope, name, steps), do: run!(scope, "suggestions.put", input(name, steps))

  defp workflow?(scope, name),
    do:
      match?(
        {:ok, _workflow},
        Wardrik.run(scope, "workflows.get", %{"owner" => "me", "name" => name})
      )

  test "makes, lists and reads suggestions, and accepting one runs its steps", %{scope: scope} do
    made = put(scope, "hello", [save_workflow("me", "hello")])

    assert %{"status" => "open", "made_by" => @owner, "note" => nil, "decided_at" => nil} = made
    assert %{"suggestions" => [^made]} = run!(scope, "suggestions.list", %{"owner" => @owner})

    assert %{"suggestions" => []} =
             run!(scope, "suggestions.list", %{"owner" => @owner, "status" => "declined"})

    assert ^made = run!(scope, "suggestions.get", %{"owner" => @owner, "name" => "hello"})
    refute workflow?(scope, "hello")

    assert %{"status" => "accepted", "decided_by" => @owner} =
             run!(scope, "suggestions.accept", %{"owner" => @owner, "name" => "hello"})

    assert workflow?(scope, "hello")

    assert :conflict =
             assert_refused(scope, "suggestions.accept", %{"owner" => @owner, "name" => "hello"})
  end

  test "keeps a declined suggestion's note, and refuses the same name again", %{scope: scope} do
    put(scope, "hello", [save_workflow("me", "hello")])
    decline = %{"owner" => @owner, "name" => "hello", "note" => "I greet myself."}

    assert %{"status" => "declined", "note" => "I greet myself."} =
             run!(scope, "suggestions.decline", decline)

    input =
      input("hello", [save_workflow("me", "hello")])

    assert {:error, %Wardrik.Error{type: :conflict, message: message}} =
             Wardrik.run(scope, "suggestions.put", input)

    assert message =~ "I greet myself."
    refute workflow?(scope, "hello")
  end

  test "runs no step unless the person may run every step", %{scope: scope} do
    put(scope, "two", [save_workflow("me", "mine"), save_workflow("locked", "theirs")])

    assert {:error, %Wardrik.Error{type: :forbidden, message: message}} =
             Wardrik.run(scope, "suggestions.accept", %{"owner" => @owner, "name" => "two"})

    assert message =~ "Step 2 (workflows.put)"
    refute workflow?(scope, "mine")

    assert %{"status" => "open"} =
             run!(scope, "suggestions.get", %{"owner" => @owner, "name" => "two"})
  end

  test "stops at a step that fails, and marks the suggestion failed", %{scope: scope} do
    remove = %{"operation" => "workflows.remove", "input" => %{"owner" => "me", "name" => "gone"}}
    put(scope, "broken", [save_workflow("me", "first"), remove, save_workflow("me", "third")])

    assert %{"status" => "failed", "note" => note} =
             run!(scope, "suggestions.accept", %{"owner" => @owner, "name" => "broken"})

    assert note =~ "Step 2 (workflows.remove) failed"
    assert workflow?(scope, "first")
    refute workflow?(scope, "third")
  end

  test "refuses steps that name no operation or don't match its input", %{scope: scope} do
    unknown = %{"operation" => "workflows.fly", "input" => %{}}
    input = input("fly", [unknown])
    assert :invalid_request = assert_refused(scope, "suggestions.put", input)

    wrong = %{"operation" => "workflows.put", "input" => %{"owner" => "me"}}
    input = input("wrong", [wrong])

    assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
             Wardrik.run(scope, "suggestions.put", input)

    assert message =~ "Step 1 (workflows.put) doesn't read"
    assert message =~ "JSON Schema"
  end

  test "keeps each maker to its number of open suggestions", %{scope: scope} do
    put(scope, "one", [save_workflow("me", "one")])
    put(scope, "two", [save_workflow("me", "two")])
    put(scope, "two", [save_workflow("me", "two-b")])

    input =
      input("three", [save_workflow("me", "three")])

    assert :conflict = assert_refused(scope, "suggestions.put", input)

    run!(scope, "suggestions.decline", %{"owner" => @owner, "name" => "one"})
    assert %{"status" => "open"} = run!(scope, "suggestions.put", input)
  end

  test "an agent's tool suggest makes a suggestion to its principal", %{
    wardrik: wardrik,
    scope: scope
  } do
    principal = %Principal{id: @owner}
    context = Wardrik.Context.new(agent_id: "acme/@maria/triage", principal: principal)
    [tool] = Wardrik.Suggestions.Tool.tools(context, wardrik.name)

    arguments =
      [save_workflow("me", "hello")]
      |> suggestion()
      |> Map.put("name", "hello")

    assert {:ok, "Suggested hello." <> _rest} = tool.run.(arguments, context)

    assert %{"made_by" => "acme/@maria/triage", "status" => "open"} =
             run!(scope, "suggestions.get", %{"owner" => @owner, "name" => "hello"})

    run!(scope, "suggestions.decline", %{"owner" => @owner, "name" => "hello"})
    assert {:error, "hello was declined." <> _rest} = tool.run.(arguments, context)

    nobody = Wardrik.Context.new(agent_id: "x")
    assert [] = Wardrik.Suggestions.Tool.tools(nobody, wardrik.name)
  end
end
