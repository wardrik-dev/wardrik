defmodule Wardrik.Operations.ConversationsReadsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Conversations.Recorder
  alias Wardrik.Test.CountingStore
  alias Wardrik.Testing.Model

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = CountingStore.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        deployment: "test",
        endpoints: endpoints
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    :ok =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.subscribe(:all)

    %{wardrik: wardrik, fake: fake, scope: owner(wardrik)}
  end

  defp talk(scope, conversation) do
    input = %{"agent" => "acme/triage", "conversation" => conversation, "content" => "Hello"}
    run!(scope, "agent.ask", input)
    until("wardrik.run.completed")
  end

  defp count_catch_up_reads(wardrik) do
    wardrik.name
    |> Recorder.name()
    |> :sys.get_state()

    CountingStore.count_reads(fn -> Conversations.catch_up(wardrik) end)
  end

  test "catching up reads as many times for five recorded conversations as for one", %{
    wardrik: wardrik,
    fake: fake,
    scope: scope
  } do
    Model.answer(fake, for(_n <- 1..5, do: answer("Done.")))
    model = "anthropic:claude-haiku-4-5"
    run!(scope, "agent.define", %{"agent" => "acme/triage", "model" => model})

    talk(scope, "c1")
    one = count_catch_up_reads(wardrik)

    for n <- 2..5, do: talk(scope, "c#{n}")
    assert count_catch_up_reads(wardrik) == one
  end
end
