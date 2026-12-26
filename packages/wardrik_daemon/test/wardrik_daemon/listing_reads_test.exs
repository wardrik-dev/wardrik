defmodule WardrikDaemon.ListingReadsTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Operations
  alias WardrikDaemon.Test.CountingStore

  setup context do
    name = :"store #{context.test}"
    store = CountingStore.new(name)

    context =
      context
      |> dirs()
      |> Map.put(:store, store)

    write(context, "config.yaml", """
    org: acme
    http: {port: #{free_port()}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    roles:
      reader: {rules: [{verbs: [read, events, list], kinds: [agent]}]}
    bindings:
      - {org: acme, role: reader, subjects: [user:acme/@ana]}
    """)

    start_daemon(context)
  end

  defp add_agents(context, numbers) do
    for number <- numbers do
      id = agent(context, "acme", "agent-#{number}")
      message = %{"content" => [%{"type" => "text", "text" => "Hi"}]}

      :ok =
        context.wardrik
        |> Wardrik.Instance.fetch!()
        |> Wardrik.Operations.Conversations.start({id, "c1"}, %{"message" => message})

      {:ok, _asleep} = Wardrik.run(context.admin, "agent.stop", %{"agent" => id})
      id
    end
  end

  defp count(scope, operation, input) do
    run = fn -> {:ok, _listed} = Wardrik.run(scope, operation, input) end
    run.()
    CountingStore.count_reads(run)
  end

  test "events.list takes as many reads for many events as for a few", context do
    ana = Wardrik.as(context.wardrik, "acme/@ana")
    [id] = add_agents(context, 1..1)

    {:ok, %{"events" => [_first, _second | _rest]}} =
      Wardrik.run(ana, "events.list", %{"agents" => [id]})

    few = count(ana, "events.list", %{"agents" => [id], "limit" => 1})
    assert count(ana, "events.list", %{"agents" => [id], "limit" => 100}) == few
  end

  test "agents.find takes as many reads for many agents as for a few", context do
    operations =
      Operations.new(
        %{store: context.daemon_store, wardrik: context.wardrik, orgs: %{org: "acme", orgs: %{}}},
        Wardrik.as(context.wardrik, "acme/@ana")
      )

    find = fn ->
      {:ok, _found} = Operations.run(operations, "agents.find", %{"owner" => "acme"})
    end

    add_agents(context, 1..3)
    find.()
    few = CountingStore.count_reads(find)
    add_agents(context, 4..20)
    find.()
    assert CountingStore.count_reads(find) == few
  end

  for operation <- ["agents.list", "conversations.list", "interrupts.list"] do
    test "#{operation} takes as many reads for many agents as for a few", context do
      ana = Wardrik.as(context.wardrik, "acme/@ana")
      add_agents(context, 1..3)
      few = count(ana, unquote(operation), %{})

      add_agents(context, 4..20)
      assert count(ana, unquote(operation), %{}) == few
    end
  end
end
