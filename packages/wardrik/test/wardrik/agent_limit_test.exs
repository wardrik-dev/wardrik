defmodule Wardrik.AgentLimitTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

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
        agents: Map.get(context, :agents, max: 2)
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    %{wardrik: wardrik, scope: owner(wardrik)}
  end

  defp define(scope, id),
    do: Wardrik.run(scope, "agent.define", %{"agent" => id, "model" => @model})

  test "refuses a new agent beyond agents.max", %{scope: scope} do
    assert {:ok, _scout} = define(scope, "acme/scout")
    assert {:ok, _triage} = define(scope, "acme/triage")

    assert {:error, %Wardrik.Error{type: :forbidden, message: message}} =
             define(scope, "acme/writer")

    assert message =~ "agents.max is 2"

    assert {:error, %Wardrik.Error{type: :not_found}} =
             Wardrik.run(scope, "agent.definition", %{"agent" => "acme/writer"})
  end

  test "defines an agent again at the limit", %{scope: scope} do
    assert {:ok, _scout} = define(scope, "acme/scout")
    assert {:ok, _triage} = define(scope, "acme/triage")

    assert {:ok, _scout} = define(scope, "acme/scout")
  end

  test "makes room when an agent is forgotten", %{scope: scope} do
    assert {:ok, _scout} = define(scope, "acme/scout")
    assert {:ok, _triage} = define(scope, "acme/triage")
    run!(scope, "agent.forget", %{"agent" => "acme/scout"})

    assert {:ok, _writer} = define(scope, "acme/writer")
  end

  @tag agents: []
  test "has no limit unless it's set", %{wardrik: wardrik, scope: scope} do
    assert Keyword.fetch!(wardrik.agents, :max) == :infinity

    for name <- ["scout", "triage", "writer"],
        do: assert({:ok, _agent} = define(scope, "acme/" <> name))
  end
end
