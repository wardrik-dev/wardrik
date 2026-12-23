defmodule Wardrik.Test.WorkerFile do
  @moduledoc "Declarations that declare `acme/worker`, as an agent file would."
  @behaviour Wardrik.Declarations

  @impl Wardrik.Declarations
  def declared?(_config, id), do: id == "acme/worker"

  @impl Wardrik.Declarations
  def reload(_config), do: []
end

defmodule Wardrik.OperationToolsTest do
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
        name: :"wardrik #{context.test}",
        authorizer:
          {Wardrik.Test.Authorizer, test: self(), decide: &Wardrik.Test.Allow.authorize(&1, [])},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        store: store,
        declarations: {Wardrik.Test.WorkerFile, nil}
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{fake: fake, scope: owner(wardrik)}
  end

  defp model(fake, script) do
    {:ok, steps} = Agent.start_link(fn -> script end)
    test = self()

    Wardrik.Testing.Model.answer(fake, fn request ->
      messages = Wardrik.Testing.Model.messages(request)
      said = text(List.last(messages))
      tools = for %{"function" => %{"name" => name}} <- request["tools"] || [], do: name
      send(test, {:prompted, said, tools})
      send(test, {:sent, Enum.map_join(messages, "\n", &text/1)})
      Agent.get_and_update(steps, &step(&1, said))
    end)
  end

  defp step(script, said) do
    {key, response} =
      Enum.find(script, fn {key, _response} -> String.contains?(said, key) end) ||
        raise "no step for: " <> said

    {response, List.keydelete(script, key, 0)}
  end

  # The first part is what was said; a user message's last says when.
  defp text(%{role: :user, content: [%{text: said} | _sent]}), do: said

  defp text(%{content: content}) when is_list(content),
    do: Enum.map_join(content, &to_string(Map.get(&1, :text, "")))

  defp text(_message), do: ""

  defp define(scope, id, definition),
    do: run!(scope, "agent.define", Map.put(definition, "agent", id))

  test "reads the deployment without asking, and leaves out what agents/* gives", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [
      {"How are things",
       calling([
         call("r0", "agents_list", %{}),
         call("r1", "agent_runs", %{"agent" => "acme/worker"}),
         call("r2", "agent_resolved", %{"agent" => "acme/worker"}),
         call("r3", "deployment_nodes", %{}),
         call("r4", "interrupts_list", %{})
       ])},
      {"\"interrupts\"", answer("All quiet.")}
    ])

    define(%{scope | actor: {:declaration, "agents/worker.md"}}, "acme/worker", %{
      "model" => @model
    })

    define(scope, "acme/ops", %{"model" => @model, "tools" => ["agents/*", "ops/read"]})

    run!(scope, "agent.ask", %{"agent" => "acme/ops", "content" => "How are things?"})
    until("wardrik.run.completed")

    assert_received {:prompted, "How are things?", tools}
    assert "tools_open" in tools
    refute "agent_runs" in tools
    assert_received {:prompted, _results, opened}
    assert "agent_runs" in opened and "deployment_nodes" in opened
    refute "audit_list" in opened

    assert %{"runs" => [%{"status" => "completed"}]} =
             run!(scope, "agent.runs", %{"agent" => "acme/ops"})

    # An agent a file declares is marked, since only a person changes it.
    assert_received {:sent, _first}
    assert_received {:sent, after_calls}
    assert after_calls =~ ~s("file":true)
  end

  test "gives every read but the ones agents/* gives, and no deciding calls", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [{"How are things", answer("All quiet.")}])

    define(scope, "acme/ops", %{
      "model" => @model,
      "tools" => ["agents/*", "ops/read"],
      "tools_on_demand" => false
    })

    run!(scope, "agent.ask", %{"agent" => "acme/ops", "content" => "How are things?"})
    until("wardrik.run.completed")

    assert_received {:prompted, "How are things?", tools}
    assert "agent_runs" in tools and "deployment_runtime" in tools and "audit_list" in tools
    assert "agent_timeline" in tools
    refute Enum.any?(tools, &(&1 in ["agent_events", "events_list"]))
    assert Enum.count(tools, &(&1 == "agent_read")) == 1
    refute Enum.any?(tools, &(&1 in ["agent_approve", "agent_deny", "agent_decide"]))
    refute Enum.any?(tools, &String.starts_with?(&1, ["hook_", "channel_", "agent_stop"]))
  end

  test "gives a read by name, without the rest", %{fake: fake, scope: scope} do
    model(fake, [{"Runs?", answer("None.")}])
    define(scope, "acme/ops", %{"model" => @model, "tools" => ["ops/agent.runs"]})

    run!(scope, "agent.ask", %{"agent" => "acme/ops", "content" => "Runs?"})
    until("wardrik.run.completed")

    assert_received {:prompted, "Runs?", ["agent_runs", "suggest", "tools_open"]}
  end

  test "asks a person before a change it was given by name", %{fake: fake, scope: scope} do
    model(fake, [
      {"Stop the worker", calling([call("s1", "agent_stop", %{"agent" => "acme/worker"})])},
      {"\"asleep\"", answer("Stopped.")}
    ])

    define(%{scope | actor: {:declaration, "agents/worker.md"}}, "acme/worker", %{
      "model" => @model
    })

    define(scope, "acme/ops", %{"model" => @model, "tools" => ["ops/agent.stop"]})

    run!(scope, "agent.ask", %{"agent" => "acme/ops", "content" => "Stop the worker"})
    until("wardrik.run.interrupted")

    assert %{"interrupts" => [%{"id" => "s1", "name" => "agent_stop"}]} =
             run!(scope, "agent.read", %{"agent" => "acme/ops"})

    run!(scope, "agent.approve", %{"agent" => "acme/ops", "interrupt" => "s1"})
    until("wardrik.run.completed")

    assert_received {:authorize,
                     %{
                       actor: {:agent, "acme/ops"},
                       action: "agent.stop",
                       resource: {:agent, "acme/worker"}
                     }}

    assert %{"status" => "asleep"} = run!(scope, "agent.read", %{"agent" => "acme/worker"})
  end

  test "never gives deciding calls, raw event logs, or what agents/* gives", %{scope: scope} do
    for tool <- [
          "ops/agent.approve",
          "ops/hook.deliver",
          "ops/events.list",
          "ops/agent.events",
          "ops/agent.define",
          "ops/nope"
        ] do
      assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
               Wardrik.run(scope, "agent.define", %{
                 "agent" => "acme/ops",
                 "model" => @model,
                 "tools" => [tool]
               })

      assert message =~ "There's no operation"
    end
  end
end
