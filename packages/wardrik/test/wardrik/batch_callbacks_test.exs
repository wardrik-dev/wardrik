defmodule Wardrik.BatchCallbacksTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  alias Wardrik.Resolved

  defmodule Names do
    @behaviour Wardrik.Resolver

    @impl true
    def resolve(_request, _test),
      do: {:ok, %Resolved{principal: maria(), defaults: %{"display_name" => "Resolved"}}}

    @impl true
    def names(ids, test) do
      send(test, {:names, ids})
      for "agt_" <> name = id <- ids, into: %{}, do: {id, name}
    end
  end

  defmodule Owners do
    @behaviour Wardrik.Authorizer

    @impl true
    def authorize(%{action: "agent.read", resource: {:agent, "agt_hidden"}}, _test),
      do: {:error, :not_found}

    def authorize(_request, _test), do: :ok

    @impl true
    def authorize_many(requests, test) do
      asked = for request <- requests, do: {request.action, request.resource}
      send(test, {:authorize_many, asked})
      Enum.map(requests, &authorize(&1, test))
    end
  end

  setup context do
    name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(name)

    wardrik =
      Wardrik.new(
        authorizer: {Owners, self()},
        resolver: {Names, self()},
        name: :"wardrik #{context.test}",
        store: store
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{scope: owner(wardrik)}
  end

  test "a list asks for all names and all decisions at once", %{scope: scope} do
    for {id, definition} <- [
          {"agt_books", %{"display_name" => "Bookkeeper"}},
          {"agt_hidden", %{}},
          {"agt_scout", %{}},
          {"agt_triage", %{}}
        ] do
      definition =
        Map.merge(definition, %{"agent" => id, "model" => "anthropic:claude-haiku-4-5"})

      run!(scope, "agent.define", definition)
    end

    assert [
             %{"id" => "agt_books", "display_name" => "Bookkeeper"},
             %{"id" => "agt_scout", "display_name" => "scout"},
             %{"id" => "agt_triage", "display_name" => "triage"}
           ] = run!(scope, "agents.list", %{})["agents"]

    assert_received {:names, ["agt_scout", "agt_triage"]}

    asked =
      for id <- ~w(agt_books agt_hidden agt_scout agt_triage), do: {"agent.read", {:agent, id}}

    assert_received {:authorize_many, ^asked}
  end
end
