defmodule Wardrik.DeploymentTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  @model "anthropic:claude-haiku-4-5"

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        endpoints: endpoints,
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        deployment: "test",
        capabilities: [tools: Wardrik.Test.Tools],
        policies: [careful: [ask: ["echo"]]],
        approval_timeout: 3600
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{fake: fake, wardrik: wardrik, scope: owner(wardrik)}
  end

  test "holds every agent a scope defines to the scope's policy", %{fake: fake, scope: scope} do
    Wardrik.Testing.Model.answer(fake, fn _request ->
      calling([call("call_1", "echo", %{})])
    end)

    ci = %{scope | policy: "careful"}

    {:ok, _agent} = Wardrik.Agent.define(ci, "acme/bot", model: @model, tools: ["tools"])

    assert {:waiting, [%Wardrik.Interrupt{id: "call_1"}]} =
             Wardrik.Agent.reply(ci, "acme/bot", "Echo")
  end

  describe "the deployment" do
    test "lists its nodes, moves an agent, and reads every definition again", %{scope: scope} do
      here = to_string(node())
      {:ok, _agent} = Wardrik.Agent.define(scope, "acme/bot", model: @model)

      assert {:ok,
              %Wardrik.Nodes{
                nodes: [%Wardrik.Node{name: ^here, agents: 1}],
                running: 0,
                idle: 1,
                parked: 0,
                asleep: 0
              }} = Wardrik.Deployment.nodes(scope)

      assert {:ok, %Wardrik.Agent{id: "acme/bot", node: ^here}} =
               Wardrik.Agent.move(scope, "acme/bot", node: here)

      assert {:error, %Wardrik.Error{type: :invalid_request}} =
               Wardrik.Agent.move(scope, "acme/bot", node: "nowhere@nohost")

      assert {:error, %Wardrik.Error{type: :not_found}} =
               Wardrik.Agent.move(scope, "acme/none", node: here)

      assert {:ok, %Wardrik.Agent{node: ^here}} = Wardrik.Agent.read(scope, "acme/bot")
      assert {:ok, [^here]} = Wardrik.Deployment.reload(scope)

      {:ok, %Wardrik.Agent{node: nil}} = Wardrik.Agent.stop(scope, "acme/bot")
    end

    test "brings only the agents it names to their definitions, where it names them", %{
      fake: fake,
      wardrik: wardrik,
      scope: scope
    } do
      test = self()

      Wardrik.Testing.Model.answer(fake, fn request ->
        [system | _messages] = Wardrik.Testing.Model.messages(request)
        %ReqLLM.Message{role: :system, content: [part | _rest]} = system
        [instructions | _today] = String.split(part.text, "\n\nToday is ")
        send(test, {:instructions, instructions})
        answer("Done.")
      end)

      for id <- ["acme/a", "acme/b"] do
        {:ok, _agent} = Wardrik.Agent.define(scope, id, model: @model, instructions: "Old.")

        :ok =
          Wardrik.Definitions.put(wardrik, id, %{"model" => @model, "instructions" => "New."})
      end

      assert {:ok, _nodes} = Wardrik.Deployment.reload(scope, agents: ["acme/a"])

      {:ok, _reply} = Wardrik.Agent.reply(scope, "acme/a", "Go")
      assert_receive {:instructions, "New."}

      {:ok, _reply} = Wardrik.Agent.reply(scope, "acme/b", "Go")
      assert_receive {:instructions, "Old."}
    end

    test "reads resource use for each node and each running agent", %{scope: scope} do
      here = to_string(node())
      {:ok, _agent} = Wardrik.Agent.define(scope, "acme/bot", model: @model)

      assert %{"nodes" => [node], "agents" => [agent]} =
               run!(scope, "deployment.runtime", %{})

      assert %{"name" => ^here, "agents" => 1, "memory" => %{"total" => total}} = node
      assert total > 0
      assert node["scheduler_utilization"] >= 0 and node["scheduler_utilization"] <= 1
      assert node["processes"]["count"] < node["processes"]["limit"]
      assert node["memory"]["persistent_term"] > 0

      if File.exists?("/proc/self/status"), do: assert(node["memory"]["resident"] > 0)

      groups = node["process_groups"]
      assert Enum.sum_by(groups, & &1["processes"]) > 0

      # Other tests' agents run on this node too.
      assert %{"application" => "wardrik_core", "processes" => agents} =
               Enum.find(groups, &(&1["module"] == "WardrikCore.Agent"))

      assert agents >= 1

      assert Enum.find(groups, &(&1["module"] == ":application_controller"))

      assert %{"application" => "kernel"} =
               Enum.find(groups, &(&1["module"] == ":code_server"))

      assert %{"agent" => "acme/bot", "node" => ^here, "processes" => 1} = agent
      assert agent["memory_bytes"] > 0

      assert %{"agents" => []} = run!(scope, "deployment.runtime", %{"limit" => 0})

      assert {:ok, %Wardrik.AgentRuntime{agent: "acme/bot", node: ^here, message_queue: 0}} =
               Wardrik.Agent.runtime(scope, "acme/bot")

      {:ok, _agent} = Wardrik.Agent.stop(scope, "acme/bot")

      assert %{"nodes" => [%{"agents" => 0}], "agents" => []} =
               run!(scope, "deployment.runtime", %{})

      assert {:error, %Wardrik.Error{type: :not_found}} = Wardrik.Agent.runtime(scope, "acme/bot")
    end
  end

  describe "the deployment's activity" do
    test "says when the deployment is busy, and when work is next due", %{
      fake: fake,
      wardrik: wardrik,
      scope: scope
    } do
      events = Wardrik.events(wardrik)
      :ok = Wardrik.EventLog.subscribe(events, :all)

      assert {:ok, %Wardrik.DeploymentActivity{busy: false, since: nil, next_at: nil}} =
               Wardrik.Deployment.activity(scope)

      ci = %{scope | policy: "careful"}
      {:ok, _agent} = Wardrik.Agent.define(ci, "acme/bot", model: @model, tools: ["tools"])

      run!(scope, "agent.trigger_set", %{
        "agent" => "acme/bot",
        "trigger" => "daily",
        "every" => "1d",
        "prompt" => "Go."
      })

      assert {:ok, %Wardrik.DeploymentActivity{busy: false, since: %DateTime{}, next_at: daily}} =
               Wardrik.Deployment.activity(scope)

      assert DateTime.diff(daily, DateTime.utc_now(), :minute) in 1435..1440

      test = self()

      Wardrik.Testing.Model.answer(fake, fn _request ->
        send(test, {:asked, self()})
        assert_receive :go
        calling([call("call_1", "echo", %{})])
      end)

      run!(scope, "agent.ask", %{"agent" => "acme/bot", "content" => "Echo"})
      assert_receive {:asked, model}

      assert {:ok, %Wardrik.DeploymentActivity{busy: true, next_at: ^daily}} =
               Wardrik.Deployment.activity(scope)

      send(model, :go)
      until("wardrik.run.interrupted")

      assert {:ok, %Wardrik.DeploymentActivity{busy: false, next_at: expires_at}} =
               Wardrik.Deployment.activity(scope)

      assert DateTime.diff(expires_at, DateTime.utc_now(), :minute) in 59..60
    end
  end
end
