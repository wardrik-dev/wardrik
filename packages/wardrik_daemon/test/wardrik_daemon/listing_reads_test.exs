defmodule WardrikDaemon.ListingReadsTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Operations
  alias WardrikDaemon.Test.CountingStore

  @definition [model: model(), policy: "careful", tools: ["box"], channels: ["slack"]]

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
    channels:
      slack: {type: slack, token: x, signing_secret: x}
    roles:
      reader: {rules: [{verbs: [read, events, list], kinds: [agent]}]}
    bindings:
      - {org: acme, role: reader, subjects: [user:acme/@ana]}
    """)

    write(context, "policies/careful.yaml", "allow: [echo]\n")
    context = start_daemon(context)
    box = %{"owner" => "acme", "name" => "box", "image" => "node:24"}

    {:ok, _saved} =
      context
      |> build_operations(context.admin)
      |> Operations.run("computers.put", box)

    context
  end

  defp build_operations(context, scope) do
    slack = {WardrikSlack, owner: "*"}

    Operations.new(
      %{
        store: context.daemon_store,
        wardrik: context.wardrik,
        orgs: %{org: "acme", orgs: %{}},
        config: %WardrikDaemon.Config{channels: [slack: slack]}
      },
      scope
    )
  end

  defp add_agents(context, numbers) do
    for number <- numbers do
      id = agent(context, "acme", "agent-#{number}", @definition)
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
    ana = Wardrik.as(context.wardrik, "acme/@ana")
    operations = build_operations(context, ana)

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

  for {kind, owner} <- [policies: "deployment", channels: "deployment", computers: "acme"] do
    test "#{kind}.list takes as many reads for many agents as for a few", context do
      operations = build_operations(context, context.admin)

      list = fn ->
        Operations.run(operations, "#{unquote(kind)}.list", %{"owner" => unquote(owner)})
      end

      add_agents(context, 1..3)
      list.()
      few = CountingStore.count_reads(list)
      add_agents(context, 4..20)

      assert {:ok, %{unquote(to_string(kind)) => listed}} = list.()
      assert 20 in Enum.map(listed, &Enum.count(&1["agents"]))
      assert CountingStore.count_reads(list) == few
    end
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

  test "an agent's worker tools take as many reads for many workers as for a few", context do
    [id] = add_agents(context, 1..1)

    tools = fn ->
      Wardrik.Workers.tools(%Wardrik.Context{agent_id: id}, wardrik: context.wardrik)
    end

    offer_tools(context, 3)
    assert [_lookup] = tools.()
    few = CountingStore.count_reads(tools)

    offer_tools(context, 17)
    assert CountingStore.count_reads(tools) == few
  end

  defp offer_tools(context, workers) do
    test = self()
    lookup = %{"name" => "lookup", "annotations" => %{"readOnlyHint" => true}}

    for _worker <- 1..workers do
      worker =
        spawn_link(fn ->
          :ok = Wardrik.Workers.offer(context.admin, [lookup])
          send(test, {:offered, self()})

          receive do
            :stop -> :ok
          end
        end)

      assert_receive {:offered, ^worker}
    end
  end
end
