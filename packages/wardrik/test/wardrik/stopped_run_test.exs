defmodule Wardrik.StoppedRunTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.EventLog.CloudEvent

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

  test "a run the agent stopped in ends under its own ID when the agent starts again",
       %{fake: fake, scope: scope, wardrik: wardrik} do
    test = self()

    held = fn _request ->
      send(test, {:generating, self()})
      receive do: (:release -> answer("Too late."))
    end

    Wardrik.Testing.Model.answer(fake, [held, answer("Done."), answer("Next.")])

    asked = %{"agent" => "acme/shop", "content" => "Hello", "id" => "m1"}
    assert %{"message" => %{"cursor" => cursor}} = run!(scope, "agent.ask", asked)
    assert %{"data" => %{"run" => %{"id" => run}}} = until("wardrik.run.started")
    assert_receive {:generating, model}, 5_000

    run!(scope, "agent.stop", %{"agent" => "acme/shop"})
    send(model, :release)

    run!(scope, "agent.ask", %{asked | "content" => "Are you there?", "id" => "m2"})

    assert follow(wardrik, cursor, run) == "wardrik.run.completed"
    until("wardrik.run.completed")

    {runs, _cursor} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.view({"acme/shop", nil}, Wardrik.EventLog.Runs)

    assert [%{status: :completed}, %{id: ^run, status: :completed}] =
             Wardrik.EventLog.Runs.runs(runs)
  end

  defp follow(wardrik, cursor, run) do
    receive do
      {Wardrik.EventLog, _log, %{"type" => "wardrik.run." <> _ = type} = event}
      when type in ["wardrik.run.completed", "wardrik.run.failed", "wardrik.run.cancelled"] ->
        if CloudEvent.trace_id(event) == run,
          do: read_end(wardrik, cursor, run),
          else: follow(wardrik, cursor, run)

      {Wardrik.EventLog, _log, _event} ->
        follow(wardrik, cursor, run)
    after
      5_000 -> flunk("The run #{run} never ended.")
    end
  end

  defp read_end(wardrik, cursor, run) do
    {:ok, %{events: events}} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.page([{"acme/shop", nil}], after: cursor)

    events
    |> Enum.filter(&(CloudEvent.trace_id(&1) == run))
    |> List.last()
    |> Map.fetch!("type")
  end
end
