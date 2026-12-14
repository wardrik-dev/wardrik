defmodule Wardrik.Test.Files do
  @moduledoc "Declarations that declare `acme/triage`, and tell the test when they're read again."
  @behaviour Wardrik.Declarations

  @impl Wardrik.Declarations
  def declared?(_test, id), do: id == "acme/triage"

  @impl Wardrik.Declarations
  def reload(test) do
    send(test, :reloaded)
    ["acme/broken: There's no tool nope here."]
  end
end

defmodule Wardrik.DeclarationsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  @model "anthropic:claude-haiku-4-5"

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    name = :"wardrik #{context.test}"

    start_supervised!({Wardrik.Store, store})

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         authorizer: {Wardrik.Test.Allow, []},
         resolver: {Wardrik.Test.Owned, name},
         name: name,
         store: store,
         declarations: {Wardrik.Test.Files, self()}
       )}
    )

    scope = owner(name)
    declaration = %{scope | actor: {:declaration, "agents/triage.md"}}

    run!(declaration, "agent.define", %{"agent" => "acme/triage", "model" => @model})
    run!(scope, "agent.define", %{"agent" => "acme/notes", "model" => @model})

    %{scope: scope, declaration: declaration}
  end

  test "changes a declared agent only as its declaration", %{
    scope: scope,
    declaration: declaration
  } do
    define = %{"agent" => "acme/triage", "model" => @model}
    instructions = %{"agent" => "acme/triage", "instructions" => "Be brief."}
    describe = %{"agent" => "acme/triage", "description" => "Triage."}
    named = %{"agent" => "acme/triage", "trigger" => "daily"}

    trigger = %{
      "agent" => "acme/triage",
      "trigger" => "daily",
      "every" => "1d",
      "prompt" => "Go."
    }

    for {id, input} <- [
          {"agent.define", define},
          {"agent.instructions_set", instructions},
          {"agent.describe", describe}
        ],
        do: assert(assert_refused(scope, id, input) == :conflict)

    assert %{} = run!(declaration, "agent.instructions_set", instructions)
    assert %{} = run!(scope, "agent.trigger_set", trigger)
    assert %{} = run!(scope, "agent.trigger_remove", named)
  end

  test "says where a definition comes from", %{scope: scope} do
    assert %{"source" => "config"} = run!(scope, "agent.definition", %{"agent" => "acme/triage"})
    assert %{"source" => "runtime"} = run!(scope, "agent.definition", %{"agent" => "acme/notes"})
  end

  test "keeps a declared agent the API asks to forget", %{scope: scope} do
    assert assert_refused(scope, "agent.forget", %{"agent" => "acme/triage"}) == :conflict

    assert %{
             "forgotten" => ["acme/notes"],
             "kept" => [%{"id" => "acme/triage", "why" => "declared by a file"}]
           } =
             run!(scope, "agents.forget", %{"agents" => ["acme/notes", "acme/triage"]})
  end

  test "lets only a declared agent write allow_after in place", %{
    scope: scope,
    declaration: declaration
  } do
    policy = %{"allow_after" => %{"outside" => ["github/add_labels"]}}

    assert %{} =
             run!(declaration, "agent.define", %{
               "agent" => "acme/triage",
               "model" => @model,
               "policy" => policy
             })

    assert assert_refused(scope, "agent.define", %{
             "agent" => "acme/notes",
             "model" => @model,
             "policy" => policy
           }) == :invalid_request
  end

  test "reads its declarations again as the deployment reloads", %{scope: scope} do
    assert %{"problems" => ["acme/broken: There's no tool nope here."]} =
             run!(scope, "deployment.reload", %{})

    assert_received :reloaded
  end
end
