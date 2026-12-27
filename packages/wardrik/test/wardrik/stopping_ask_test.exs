defmodule Wardrik.StoppingAskTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  @moduletag :capture_log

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

  test "answers unavailable when the agent stops before it takes a message, which a retry delivers once",
       %{fake: fake, scope: scope, wardrik: wardrik} do
    Wardrik.Testing.Model.answer(fake, [answer("Done.")])

    pid =
      wardrik
      |> Wardrik.agents()
      |> WardrikCore.whereis("acme/shop")

    :ok = :sys.suspend(pid)
    send(pid, {:durable, {:sync_and_stop, :shutdown}})
    1 = :erlang.trace(pid, true, [:receive])

    message = %{"agent" => "acme/shop", "content" => "Hello", "id" => "m1"}
    asking = Task.async(fn -> Wardrik.run(scope, "agent.ask", message) end)
    assert_receive {:trace, ^pid, :receive, {:"$gen_call", _from, {:ask, "Hello", _metadata}}}
    :ok = :sys.resume(pid)

    assert {:error, %Wardrik.Error{type: :unavailable, message: why}} = Task.await(asking)
    assert why =~ "acme/shop stopped before it took the message"

    assert %{"message" => %{"id" => "m1"}} = run!(scope, "agent.ask", message)
    assert %{"data" => %{"run" => run}} = until("wardrik.run.started")
    assert run["message_ids"] == ["m1"]
    until("wardrik.run.completed")

    assert %{"message" => %{"id" => "m1"}} = run!(scope, "agent.ask", message)
    refute_receive {Wardrik.EventLog, _log, %{"type" => "wardrik.run.started"}}, 200
  end
end
