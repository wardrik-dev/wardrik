defmodule Wardrik.ResentMessageTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    name = :"wardrik #{context.test}"

    wardrik =
      Wardrik.new(
        name: name,
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, name},
        store: store,
        endpoints: endpoints
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    :ok =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.subscribe(:all)

    scope = owner(wardrik)
    definition = %{"agent" => "acme/shop", "model" => "anthropic:claude-haiku-4-5"}
    run!(scope, "agent.define", definition)
    %{fake: fake, scope: scope, wardrik: wardrik}
  end

  test "answers unavailable when the agent doesn't confirm a message in time, which it still gets",
       %{fake: fake, scope: scope, wardrik: wardrik} do
    Wardrik.Testing.Model.answer(fake, [answer("Done.")])

    pid =
      wardrik
      |> Wardrik.agents()
      |> WardrikCore.whereis("acme/shop")

    :ok = :sys.suspend(pid)
    message = %{"agent" => "acme/shop", "content" => "Hello", "id" => "m1"}

    assert {:error, %Wardrik.Error{type: :unavailable, message: why}} =
             Wardrik.run(scope, "agent.ask", message)

    assert why =~ "acme/shop is too busy"

    :ok = :sys.resume(pid)
    assert %{"data" => %{"run" => run}} = until("wardrik.run.started")
    assert run["message_ids"] == ["m1"]
    until("wardrik.run.completed")
  end

  test "ignores a message it already has, and returns the cursor its answer follows",
       %{fake: fake, scope: scope, wardrik: wardrik} do
    Wardrik.Testing.Model.answer(fake, [answer("One."), answer("Two.")])
    message = %{"agent" => "acme/shop", "content" => "Hello", "id" => "m1"}

    assert %{"message" => %{"cursor" => cursor}} = run!(scope, "agent.ask", message)
    until("wardrik.run.completed")

    assert %{"message" => %{"id" => "m1", "cursor" => again}} =
             run!(scope, "agent.ask", message)

    assert list_types(wardrik, again) == list_types(wardrik, cursor)
    assert "wardrik.run.completed" in list_types(wardrik, again)

    run!(scope, "agent.ask", %{message | "id" => "m2"})
    assert %{"data" => %{"run" => run}} = until("wardrik.run.started")
    assert run["message_ids"] == ["m2"]
    until("wardrik.run.completed")
  end

  defp list_types(wardrik, cursor) do
    {:ok, %{events: events}} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.page([{"acme/shop", nil}], after: cursor)

    Enum.map(events, & &1["type"])
  end
end
