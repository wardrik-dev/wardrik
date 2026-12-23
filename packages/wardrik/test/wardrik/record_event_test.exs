defmodule Wardrik.RecordEventTest.Refunds do
  @moduledoc "A capability whose tool records a refund as the host's own event."
  @behaviour Wardrik.Capability

  @impl true
  def tools(_context, _opts) do
    tool =
      Wardrik.Tool.new!(
        name: "refund",
        description: "Refunds an order.",
        schema: [order_id: [type: :string, required: true]],
        run: &refund/2
      )

    [tool]
  end

  defp refund(%{order_id: order_id}, context) do
    :ok = Wardrik.record_event(context, "my_app.refund.issued", %{order_id: order_id, usd: 40})
    {:ok, "Refunded #{order_id}."}
  end
end

defmodule Wardrik.RecordEventTest.Sink do
  @moduledoc "Sends the test each kept event."
  @behaviour Wardrik.Sink

  @impl true
  def handle_event(event, test: test), do: send(test, {:kept, event})
end

defmodule Wardrik.RecordEventTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.RecordEventTest.Refunds
  alias Wardrik.RecordEventTest.Sink

  @model "anthropic:claude-haiku-4-5"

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
        endpoints: endpoints,
        capabilities: [refunds: {Refunds, []}],
        sinks: [{Sink, test: self()}]
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    events = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(events, :all)

    scope = owner(wardrik)

    definition = %{
      "agent" => "acme/shop",
      "model" => @model,
      "tools" => ["refunds"],
      "policy" => %{"allow" => ["refund"]}
    }

    run!(scope, "agent.define", definition)

    %{fake: fake, scope: scope}
  end

  test "keeps a tool's own event, and lists it with the run's", %{fake: fake, scope: scope} do
    refund = calling([call("c1", "refund", %{"order_id" => "A-1"})])
    Wardrik.Testing.Model.answer(fake, [refund, answer("Done.")])

    run!(scope, "agent.ask", %{"agent" => "acme/shop", "content" => "Refund A-1"})

    recorded = until("my_app.refund.issued")
    completed = until("wardrik.run.completed")

    assert recorded["data"] == %{"order_id" => "A-1", "usd" => 40}
    assert recorded["subject"] == "agents/acme%2Fshop"
    refute Map.has_key?(recorded, "dataschema")
    assert recorded["traceparent"] =~ completed["data"]["run"]["id"]

    assert_receive {:kept, %Wardrik.Event{type: "my_app.refund.issued"}}

    only_refunds = %{"agent" => "acme/shop", "types" => ["my_app.refund.issued"]}
    %{"events" => listed} = run!(scope, "agent.events", only_refunds)
    assert [%{"type" => "my_app.refund.issued"}] = listed

    assert %{"items" => [_asked, %{"kind" => "run", "status" => "completed"}]} =
             run!(scope, "agent.timeline", %{"agent" => "acme/shop"})

    assert %{"runs" => [%{"status" => "completed"}]} =
             run!(scope, "agent.runs", %{"agent" => "acme/shop"})
  end

  test "refuses built-in types, and types that aren't dotted lowercase words" do
    context =
      Wardrik.Context.new(agent_id: "acme/shop", model: @model, span: WardrikCore.Span.root())

    assert_raise ArgumentError, ~r/built-in event type/, fn ->
      Wardrik.record_event(context, "wardrik.run.started", %{})
    end

    assert_raise ArgumentError, ~r/isn't an event type/, fn ->
      Wardrik.record_event(context, "refund", %{})
    end

    assert_raise ArgumentError, ~r/isn't an event type/, fn ->
      Wardrik.record_event(context, "My_App.Refund", %{})
    end
  end
end
