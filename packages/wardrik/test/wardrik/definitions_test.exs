defmodule Wardrik.DefinitionsTest do
  use ExUnit.Case, async: false
  use Mimic

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Definition

  @model "anthropic:claude-haiku-4-5"

  setup :set_mimic_global

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        capabilities: [tools: Wardrik.Test.Tools, block: {Wardrik.Test.Blocking, self()}],
        tool_sets: [kit: ["tools", "files"], broken: ["tools", "nope"]],
        policies: [careful: [ask: ["echo"]]],
        middleware: [{Wardrik.Test.Tell, self()}],
        mcp: Map.get(context, :mcp, []),
        idle_timeout: Map.get(context, :idle_timeout, 900),
        model_options: Map.get(context, :model_options, []),
        defaults: Map.get(context, :defaults, %{})
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{wardrik: wardrik, scope: owner(wardrik)}
  end

  defp answers(responses) do
    {:ok, queue} = Agent.start_link(fn -> responses end)

    stub(ReqLLM, :stream_text, fn _model, messages, _opts ->
      send(self_test(), {:prompted, messages})
      {:ok, Agent.get_and_update(queue, fn [next | rest] -> {next, rest} end)}
    end)
  end

  defp self_test, do: Process.whereis(:definitions_test)

  defp define(scope, id, definition),
    do: run!(scope, "agent.define", Map.put(definition, "agent", id))

  defp system(messages) do
    assert [%{role: :system, content: [%{text: text}]} | _rest] = messages
    [instructions, today] = String.split(text, "\n\nToday is ")
    assert today =~ ~r/^\w+day, \w+ \d+, \d{4}, in the .+ time zone \(.+\)\.$/
    instructions
  end

  setup do
    Process.register(self(), :definitions_test)
    :ok
  end

  describe "defining" do
    test "starts the agent, and keeps its definition", %{scope: scope} do
      answers([answer("Nothing.")])
      definition = %{"model" => @model, "instructions" => "Be brief.", "tools" => ["tools"]}

      assert %{"status" => "idle"} = define(scope, "acme/triage", definition)

      assert %{"definition" => ^definition, "missing" => []} =
               run!(scope, "agent.definition", %{"agent" => "acme/triage"})

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      assert_receive {:prompted, messages}
      assert system(messages) == "Be brief."
      until("wardrik.run.completed")
    end

    test "tells the agent today's date in its own time zone", %{scope: scope} do
      answers([answer("Nothing.")])

      define(scope, "acme/triage", %{
        "model" => @model,
        "instructions" => "Be brief.",
        "timezone" => "America/Los_Angeles"
      })

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      assert_receive {:prompted, [%{role: :system, content: [%{text: text}]} | _rest]}
      assert text =~ "in the America/Los_Angeles time zone (P"
      until("wardrik.run.completed")
    end

    test "moves triggers without a timezone when the deployment's zone changes", %{
      scope: scope
    } do
      triggers = [
        %{"name" => "daily", "every" => "0 9 * * *", "prompt" => "Go."},
        %{
          "name" => "berlin",
          "every" => "0 9 * * *",
          "timezone" => "Europe/Berlin",
          "prompt" => "Go."
        }
      ]

      define(scope, "acme/triage", %{"model" => @model, "triggers" => triggers})
      wardrik = %{Wardrik.Instance.fetch!(scope.wardrik) | timezone: "America/Los_Angeles"}
      :ok = Wardrik.Operations.TriggerZones.sync(wardrik)

      zones =
        wardrik
        |> Wardrik.triggers()
        |> Wardrik.Triggers.list("acme/triage")
        |> Map.new(fn {trigger, _next_at} -> {trigger.name, trigger.timezone} end)

      assert zones == %{"daily" => "America/Los_Angeles", "berlin" => "Europe/Berlin"}
    end

    test "brings a running agent to its new definition from its next turn", %{scope: scope} do
      answers([answer("One."), answer("Two.")])
      define(scope, "acme/triage", %{"model" => @model, "instructions" => "Be brief."})
      define(scope, "acme/triage", %{"model" => @model, "instructions" => "Be kind."})

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      assert_receive {:prompted, messages}
      assert system(messages) == "Be kind."
    end

    test "holds the agent to the policy it names", %{scope: scope} do
      answers([calling([call("call_1", "echo", %{"text" => "hi"})]), answer("Done.")])

      define(scope, "acme/triage", %{
        "model" => @model,
        "tools" => ["tools"],
        "policy" => "careful"
      })

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Echo hi"})
      until("wardrik.run.interrupted")

      assert %{"status" => "parked", "interrupts" => [%{"id" => "call_1"}]} =
               run!(scope, "agent.read", %{"agent" => "acme/triage"})
    end

    test "waits on a person as long as the server says, unless the definition sets approval_timeout",
         %{wardrik: wardrik} do
      definition = %{"model" => @model}
      assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/triage", definition)
      assert opts[:approval_timeout] == :timer.seconds(wardrik.approval_timeout)

      for {timeout, ms} <- [{60, 60_000}, {"infinity", :infinity}] do
        definition = Map.put(definition, "approval_timeout", timeout)
        assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/triage", definition)
        assert Wardrik.Setup.agent(wardrik, opts)[:approval_timeout] == ms
      end
    end

    test "makes 25 rounds of tool calls unless max_iterations says, or infinity for no limit", %{
      wardrik: wardrik
    } do
      definition = %{"model" => @model}
      assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/triage", definition)
      assert opts[:max_rounds] == 25

      for {iterations, rounds} <- [{3, 3}, {"infinity", :infinity}] do
        definition = Map.put(definition, "max_iterations", iterations)
        assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/triage", definition)
        assert opts[:max_rounds] == rounds
      end
    end

    test "drops a finished turn's reasoning unless keep_reasoning says to keep it", %{
      wardrik: wardrik
    } do
      definition = %{"model" => @model}
      assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/triage", definition)
      assert opts[:keep_reasoning] == false

      definition = Map.put(definition, "keep_reasoning", true)
      assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/triage", definition)
      assert opts[:keep_reasoning] == true
    end

    test "refuses what it doesn't know", %{scope: scope} do
      base = %{"agent" => "acme/triage", "model" => @model}

      assert assert_refused(scope, "agent.define", Map.put(base, "tools", ["nope"])) ==
               :invalid_request

      assert assert_refused(scope, "agent.define", Map.put(base, "policy", "lax")) ==
               :invalid_request

      assert assert_refused(scope, "agent.define", Map.put(base, "policy", %{"maybe" => []})) ==
               :invalid_request

      assert assert_refused(scope, "agent.define", Map.put(base, "model", "nope:nope")) ==
               :invalid_request

      assert assert_refused(scope, "agent.define", Map.delete(base, "model")) == :invalid_request

      assert assert_refused(scope, "agent.define", Map.put(base, "notify", "ops")) ==
               :invalid_request

      assert assert_refused(scope, "agent.define", Map.put(base, "channels", ["slack"])) ==
               :invalid_request

      from_file = [%{"every" => "30m", "prompt_file" => "HEARTBEAT.md"}]

      assert assert_refused(scope, "agent.define", Map.put(base, "triggers", from_file)) ==
               :invalid_request

      for trigger <- [
            %{"every" => "30m", "prompt_file" => "/etc/passwd"},
            %{"every" => "30m", "prompt_file" => "H.md", "prompt" => "Go."}
          ] do
        assert assert_refused(
                 scope,
                 "agent.define",
                 Map.merge(base, %{"tools" => ["files"], "triggers" => [trigger]})
               ) == :invalid_request
      end

      unread = [%{"every" => "often", "prompt" => "Go."}]

      assert assert_refused(scope, "agent.define", Map.put(base, "triggers", unread)) ==
               :invalid_request

      assert assert_refused(scope, "agent.definition", %{"agent" => "acme/triage"}) == :not_found
    end

    test "says everything wrong with a definition at once", %{scope: scope} do
      assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
               Wardrik.run(scope, "agent.define", %{
                 "agent" => "acme/triage",
                 "model" => "nope:x",
                 "tools" => ["nope", "nada"],
                 "channels" => ["slack"],
                 "triggers" => [%{"every" => "often", "prompt" => "Go."}]
               })

      assert message =~ "nope:x isn't a model: there's no provider nope."
      assert message =~ "There's no tool nope here. There's no tool nada here."
      assert message =~ "There's no channel slack here."
      assert message =~ "often is neither a cron expression nor an interval"
    end

    test "gives every entry of a tool set the tools name", %{scope: scope} do
      assert %{"agent" => %{"id" => "acme/triage"}} =
               define(scope, "acme/triage", %{"model" => @model, "tools" => ["kit"]})

      assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
               Wardrik.run(scope, "agent.define", %{
                 "agent" => "acme/other",
                 "model" => @model,
                 "tools" => ["broken"]
               })

      assert message == "There's no tool nope here."
    end

    test "takes a model the catalog doesn't list, from a provider it knows", %{scope: scope} do
      assert %{"model" => "anthropic:claude-tuned-1"} =
               define(scope, "acme/triage", %{"model" => "anthropic:claude-tuned-1"})
    end

    test "lists each agent with its description and model", %{scope: scope} do
      define(scope, "acme/triage", %{"model" => @model, "description" => "Sorts the queue."})

      assert [%{"id" => "acme/triage", "description" => "Sorts the queue.", "model" => @model}] =
               run!(scope, "agents.list", %{})["agents"]

      assert %{"description" => "Sorts the queue.", "model" => @model} =
               run!(scope, "agent.read", %{"agent" => "acme/triage"})
    end

    @tag defaults: %{"display_name" => "Helper"}
    test "lists each agent by its own display name, or else the deployment's", %{scope: scope} do
      define(scope, "acme/triage", %{"model" => @model, "display_name" => "Triage desk"})
      define(scope, "acme/scout", %{"model" => @model})

      assert [
               %{"id" => "acme/scout", "display_name" => "Helper"},
               %{"id" => "acme/triage", "display_name" => "Triage desk"}
             ] = run!(scope, "agents.list", %{})["agents"]
    end

    @tag mcp: [{"down", [transport: {:stdio, command: "no-such-mcp-server"}]}]
    test "gives every tool and server for *, and says which offer nothing yet", %{scope: scope} do
      answers([answer("Hi.")])
      define(scope, "acme/@maria/notes", %{"model" => @model, "tools" => ["*"], "timeout" => 60})

      assert %{"missing" => ["down/*"]} =
               run!(scope, "agent.definition", %{"agent" => "acme/@maria/notes"})

      run!(scope, "agent.ask", %{"agent" => "acme/@maria/notes", "content" => "Hi"})
      assert_receive {:middleware, "acme/@maria/notes"}
      until("wardrik.run.completed")
    end

    test "builds a definition in Elixir" do
      definition =
        Definition.new!(
          model: @model,
          tools: ["github/*"],
          idle_timeout: :infinity,
          policy: [ask: ["github/*"], budget: [usd: 5, per: :day]]
        )

      assert %Definition{
               model: @model,
               tools: ["github/*"],
               idle_timeout: :infinity,
               policy: %{"ask" => ["github/*"], "budget" => %{"usd" => 5, "per" => "day"}}
             } = definition

      assert Definition.to_json(definition) == %{
               "model" => @model,
               "tools" => ["github/*"],
               "idle_timeout" => "infinity",
               "policy" => %{"ask" => ["github/*"], "budget" => %{"usd" => 5, "per" => "day"}}
             }

      assert_raise ArgumentError, fn -> Definition.new!(model: @model, colour: "blue") end
    end
  end

  describe "in Elixir" do
    test "defines, reads and decides with structs", %{scope: scope} do
      answers([
        calling([call("call_1", "echo", %{}), call("call_2", "echo", %{})]),
        answer("Done.")
      ])

      definition = Definition.new!(model: @model, tools: ["tools"], policy: "careful")

      assert {:ok, %Wardrik.Agent{id: "acme/triage", status: :idle}} =
               Wardrik.Agent.define(scope, "acme/triage", definition)

      assert {:ok, ^definition, []} = Wardrik.Agent.definition(scope, "acme/triage")

      Wardrik.Agent.ask(scope, "acme/triage", "Echo twice")
      until("wardrik.run.interrupted")

      assert {:ok, [%Wardrik.Interrupt{agent: "acme/triage"}, %Wardrik.Interrupt{}]} =
               Wardrik.Interrupts.list(scope)

      assert {:ok,
              [%Wardrik.Decision{decision: :approved}, %Wardrik.Decision{decision: :rejected}]} =
               Wardrik.Agent.decide(scope,
                 agent: "acme/triage",
                 decisions: %{"call_1" => {:approve, "Go."}, "call_2" => {:deny, "No."}}
               )

      assert %{"data" => %{"resolved_by" => %{"id" => "acme/@maria"}}} =
               until("wardrik.interrupt.resolved")

      until("wardrik.run.completed")

      assert {:ok, %Wardrik.Agent{status: :asleep}} = Wardrik.Agent.stop(scope, "acme/triage")
      until("wardrik.agent.stopped")
      assert {:ok, %Wardrik.Agent{status: :idle}} = Wardrik.Agent.spawn(scope, "acme/triage")
      assert {:ok, []} = Wardrik.Agent.calls(scope, "acme/triage")

      assert {:ok, %Wardrik.Forgotten{forgotten: ["acme/triage"], kept: [], failed: []}} =
               Wardrik.Agents.forget(scope, agents: ["acme/triage"])
    end

    test "replies with interrupts to approve as they are, in any conversation", %{scope: scope} do
      calling = calling([call("call_1", "echo", %{})])
      answers([calling, answer("Echoed."), calling, answer("Echoed.")])

      {:ok, _agent} =
        Wardrik.Agent.define(scope, "acme/triage",
          model: @model,
          tools: ["tools"],
          policy: "careful"
        )

      for conversation <- [nil, "C1"] do
        assert {:waiting, [interrupt]} =
                 Wardrik.Agent.reply(scope, "acme/triage", "Echo", conversation: conversation)

        assert %Wardrik.Interrupt{agent: "acme/triage", conversation: ^conversation} = interrupt

        assert {:ok, [%Wardrik.Decision{id: "call_1", decision: :approved}]} =
                 Wardrik.Agent.approve(scope, interrupt: interrupt)

        assert until("wardrik.run.completed")["conversation"] == conversation
      end
    end

    test "defines from a keyword list", %{scope: scope} do
      assert {:ok, %Wardrik.Agent{status: :idle}} =
               Wardrik.Agent.define(scope, "acme/triage",
                 model: @model,
                 instructions: "Be brief."
               )

      assert {:ok, []} = Wardrik.Agents.cancel(scope)
    end

    test "defines with a policy built in Elixir", %{scope: scope} do
      answers([calling([call("call_1", "echo", %{})]), answer("Done.")])

      policy =
        Wardrik.Policy.new!(
          ask: %{"echo" => "Echo needs a person."},
          default: [read_only: :allow, else: :deny],
          budget: [usd: 5.00, per: :week]
        )

      assert {:ok, %Wardrik.Agent{status: :idle}} =
               Wardrik.Agent.define(scope, "acme/triage",
                 model: @model,
                 tools: ["tools"],
                 policy: policy
               )

      assert {:ok, %Definition{policy: json}, []} =
               Wardrik.Agent.definition(scope, "acme/triage")

      assert {:ok, ^policy} = Wardrik.Policy.decode(json)

      Wardrik.Agent.ask(scope, "acme/triage", "Echo")
      until("wardrik.run.interrupted")

      assert {:ok, [%Wardrik.Interrupt{message: "Echo needs a person."}]} =
               Wardrik.Interrupts.list(scope)
    end
  end

  describe "changing part of a definition" do
    test "changes the fields it names, and keeps the rest of the definition", %{scope: scope} do
      define(scope, "acme/triage", %{
        "model" => @model,
        "instructions" => "Be brief.",
        "tools" => ["tools"],
        "description" => "Triages."
      })

      run!(scope, "agent.instructions_set", %{
        "agent" => "acme/triage",
        "instructions" => "Be kind."
      })

      run!(scope, "agent.describe", %{"agent" => "acme/triage", "display_name" => "Triage"})

      assert %{
               "definition" => %{
                 "model" => @model,
                 "instructions" => "Be kind.",
                 "tools" => ["tools"],
                 "description" => "Triages.",
                 "display_name" => "Triage"
               }
             } = run!(scope, "agent.definition", %{"agent" => "acme/triage"})
    end

    test "brings a running agent to its new instructions from its next turn", %{scope: scope} do
      answers([answer("One.")])
      define(scope, "acme/triage", %{"model" => @model, "instructions" => "Be brief."})

      run!(scope, "agent.instructions_set", %{
        "agent" => "acme/triage",
        "instructions" => "Be kind."
      })

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      assert_receive {:prompted, messages}
      assert system(messages) == "Be kind."
    end

    test "refuses a field the definition can't take, and an agent with no definition", %{
      scope: scope
    } do
      define(scope, "acme/triage", %{"model" => @model})

      assert assert_refused(scope, "agent.notify_set", %{
               "agent" => "acme/triage",
               "notify" => "ops"
             }) ==
               :invalid_request

      assert assert_refused(scope, "agent.describe", %{"agent" => "acme/triage"}) ==
               :invalid_request

      assert assert_refused(scope, "agent.context_set", %{"agent" => "acme/none", "context" => []}) ==
               :not_found
    end
  end

  describe "listing" do
    test "pages the agents in order, after a cursor", %{scope: scope} do
      for name <- ~w(c a b), do: define(scope, "acme/" <> name, %{"model" => @model})

      assert %{"agents" => [%{"id" => "acme/a"}, %{"id" => "acme/b"}], "next" => next} =
               run!(scope, "agents.list", %{"limit" => 2})

      assert %{"agents" => [%{"id" => "acme/c"}], "next" => nil} =
               run!(scope, "agents.list", %{"limit" => 2, "after" => next})

      assert %{"agents" => [_a, _b, _c], "next" => nil} = run!(scope, "agents.list", %{})
      assert assert_refused(scope, "agents.list", %{"after" => "nope"}) == :invalid_request
    end
  end

  describe "sleeping" do
    test "stops an agent, and wakes it when it's asked", %{scope: scope} do
      answers([answer("Awake.")])
      define(scope, "acme/triage", %{"model" => @model})

      assert %{"agent" => %{"status" => "asleep"}} =
               run!(scope, "agent.stop", %{"agent" => "acme/triage"})

      until("wardrik.agent.stopped")

      assert %{"status" => "asleep"} = run!(scope, "agent.read", %{"agent" => "acme/triage"})
      assert %{"agents" => [%{"status" => "asleep"}]} = run!(scope, "agents.list", %{})
      assert %{"calls" => []} = run!(scope, "agent.calls", %{"agent" => "acme/triage"})
      assert %{"status" => "asleep"} = run!(scope, "agent.read", %{"agent" => "acme/triage"})

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      until("wardrik.run.completed")

      assert %{"status" => "idle"} = run!(scope, "agent.read", %{"agent" => "acme/triage"})
    end

    test "starts an agent that sleeps", %{scope: scope} do
      define(scope, "acme/triage", %{"model" => @model})
      run!(scope, "agent.stop", %{"agent" => "acme/triage"})
      until("wardrik.agent.stopped")

      assert %{"agent" => %{"status" => "idle"}} =
               run!(scope, "agent.spawn", %{"agent" => "acme/triage"})
    end

    @tag idle_timeout: 0.05
    test "puts an agent to sleep once it has had nothing to do", %{scope: scope} = context do
      define(scope, "acme/triage", %{"model" => @model})

      ref =
        context.wardrik
        |> Wardrik.Operations.Running.whereis("acme/triage")
        |> Process.monitor()

      until("wardrik.agent.stopped")
      assert_receive {:DOWN, ^ref, :process, _pid, _reason}
      assert %{"status" => "asleep"} = run!(scope, "agent.read", %{"agent" => "acme/triage"})
    end
  end

  describe "defaults" do
    test "gives a definition what the Wardrik's defaults say, where it says nothing", context do
      store_name = :"defaults store #{context.test}"
      store = Wardrik.Test.Store.new(store_name)

      wardrik =
        Wardrik.new(
          authorizer: {Wardrik.Test.Allow, []},
          resolver: {Wardrik.Test.Owned, :"defaults #{context.test}"},
          name: :"defaults #{context.test}",
          store: store,
          defaults: %{model: @model, idle_timeout: 60}
        )

      start_supervised!({Wardrik.Store, store}, id: :defaults_store)

      assert {:ok, opts} =
               Wardrik.Resolution.resolve(wardrik, "acme/worker", %{"instructions" => "Work."})

      assert opts[:model] == @model
      assert Wardrik.Resolution.idle_timeout(wardrik, "acme/worker", %{}) == 60_000

      assert Wardrik.Resolution.idle_timeout(wardrik, "acme/worker", %{"idle_timeout" => 5}) ==
               5_000
    end
  end

  describe "conversations" do
    test "runs one on its agent's definition, with a history of its own", %{
      wardrik: wardrik,
      scope: scope
    } do
      answers([answer("Hello.")])
      define(scope, "acme/triage", %{"model" => @model, "instructions" => "Be brief."})
      input = %{"agent" => "acme/triage", "conversation" => "C1-1696.1234"}

      run!(scope, "agent.ask", Map.put(input, "content", "Hi"))
      assert_receive {:prompted, messages}
      assert system(messages) == "Be brief."
      until("wardrik.run.completed")

      agents = Wardrik.agents(wardrik)
      conversation = WardrikCore.whereis(agents, {"acme/triage", "C1-1696.1234"})
      assert [_asked, _answered] = WardrikCore.history(conversation)

      own = WardrikCore.whereis(agents, "acme/triage")
      assert WardrikCore.history(own) == []
      assert run!(scope, "agent.timeline", %{"agent" => "acme/triage"})["items"] == []

      assert %{"agent" => agent, "conversation" => "C1-1696.1234"} =
               run!(scope, "agent.read", input)

      assert agent == %{"id" => "acme/triage"}
      read = run!(scope, "agent.read", %{"agent" => "acme/triage"})
      refute Map.has_key?(read, "conversation")
    end

    test "has no definition or triggers of its own", %{scope: scope} do
      define(scope, "acme/triage", %{"model" => @model})
      conversation = %{"agent" => "acme/triage", "conversation" => "C1-1696.1234"}

      assert assert_refused(scope, "agent.define", Map.put(conversation, "model", @model)) ==
               :invalid_request

      assert assert_refused(
               scope,
               "agent.trigger_set",
               Map.merge(conversation, %{"trigger" => "daily", "every" => "1d", "prompt" => "Go."})
             ) == :invalid_request

      assert assert_refused(scope, "agent.ask", %{
               "agent" => "acme/other",
               "conversation" => "C1",
               "content" => "Hi"
             }) == :not_found
    end

    test "is reached through its agent's authorization, which is told the conversation", %{
      wardrik: wardrik,
      scope: scope
    } do
      answers([answer("Hello.")])
      define(scope, "acme/triage", %{"model" => @model})
      define(scope, "acme/other", %{"model" => @model})
      input = %{"agent" => "acme/triage", "conversation" => "C1", "content" => "Hi"}
      test = self()

      only = fn id ->
        decide = fn %{resource: resource} = request ->
          send(test, {:authorize, request})
          if resource == {:agent, id}, do: :ok, else: {:error, :not_found}
        end

        Wardrik.as(wardrik, "acme/@jon", context: %{decide: decide})
      end

      assert assert_refused(only.("acme/other"), "agent.ask", input) == :not_found

      run!(only.("acme/triage"), "agent.ask", input)

      assert_received {:authorize,
                       %{
                         action: "agent.ask",
                         resource: {:agent, "acme/triage"},
                         context: %{conversation: "C1"}
                       }}

      until("wardrik.run.completed")
    end

    test "forgets an agent's conversations with it", %{wardrik: wardrik, scope: scope} do
      answers([answer("Hello.")])
      define(scope, "acme/triage", %{"model" => @model})
      conversation = %{"agent" => "acme/triage", "conversation" => "C1"}
      run!(scope, "agent.ask", Map.put(conversation, "content", "Hi"))
      until("wardrik.run.completed")

      agents = Wardrik.agents(wardrik)
      assert {"acme/triage", "C1"} in WardrikCore.list(agents)

      run!(scope, "agent.forget", %{"agent" => "acme/triage"})

      assert WardrikCore.list(agents) == []
      assert assert_refused(scope, "agent.read", conversation) == :not_found
      assert run!(scope, "agents.list", %{})["agents"] == []
    end

    test "forgets an agent's event logs, what it spent and the questions it was asked", %{
      wardrik: wardrik,
      scope: scope
    } do
      answers([answer("Hello.")])
      define(scope, "acme/triage", %{"model" => @model})
      define(scope, "acme/other", %{"model" => @model})
      conversation = %{"agent" => "acme/triage", "conversation" => "C1"}
      run!(scope, "agent.ask", Map.put(conversation, "content", "Hi"))
      until("wardrik.run.completed")

      Wardrik.Spending.count(wardrik, "acme/triage", %{}, %{input_tokens: 10, usd: 0.01})

      :ok =
        Wardrik.Delegation.record_ask(wardrik,
          asker: {"acme/other", nil},
          agent: "acme/triage",
          message: "msg_1"
        )

      run!(scope, "agent.forget", %{"agent" => "acme/triage"})

      store = Wardrik.Store.scope(wardrik.store, "wardrik")
      events = Wardrik.events(wardrik)

      assert {:ok, %{events: []}} = Wardrik.EventLog.page(events, ["acme/triage"])
      assert Wardrik.Spending.today(wardrik, "acme/triage") == %{"tokens" => 0, "usd" => 0}
      assert Wardrik.Store.get(store, "spending/acme/triage") == nil
      assert Wardrik.Store.keys(store, "delegation/asked/acme%2Ftriage/") == []
    end

    test "forgets an agent's files, so a new agent with its ID starts without them", %{
      scope: scope
    } do
      define(scope, "acme/triage", %{"model" => @model})
      file = %{"agent" => "acme/triage", "path" => "notes.md", "content" => "Private."}
      run!(scope, "agent.file_put", file)

      run!(scope, "agent.forget", %{"agent" => "acme/triage"})
      define(scope, "acme/triage", %{"model" => @model})

      assert run!(scope, "agent.files", %{"agent" => "acme/triage"}) == %{"files" => []}
    end

    test "clears a conversation, and leaves the agent's own history", %{
      wardrik: wardrik,
      scope: scope
    } do
      answers([answer("Hello."), answer("Hey.")])
      define(scope, "acme/triage", %{"model" => @model})
      conversation = %{"agent" => "acme/triage", "conversation" => "C1"}

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      until("wardrik.run.completed")
      run!(scope, "agent.ask", Map.put(conversation, "content", "Hey"))
      until("wardrik.run.completed")

      assert %{"status" => "idle", "conversation" => "C1"} =
               run!(scope, "agent.clear", conversation)

      agents = Wardrik.agents(wardrik)
      cleared = WardrikCore.whereis(agents, {"acme/triage", "C1"})
      assert WardrikCore.history(cleared) == []

      own = WardrikCore.whereis(agents, "acme/triage")
      assert [_asked, _answered] = WardrikCore.history(own)

      assert %{"items" => []} = run!(scope, "agent.timeline", conversation)

      assert %{"items" => [%{"kind" => "user", "text" => "Hi"}, _run]} =
               run!(scope, "agent.timeline", %{"agent" => "acme/triage"})
    end

    @tag idle_timeout: 0.05
    test "sleeps once it has had nothing to do", %{scope: scope} do
      answers([answer("Hello.")])
      define(scope, "acme/triage", %{"model" => @model})

      run!(scope, "agent.ask", %{
        "agent" => "acme/triage",
        "conversation" => "C1",
        "content" => "Hi"
      })

      assert_receive {Wardrik.EventLog, {"acme/triage", "C1"},
                      %{"type" => "wardrik.agent.stopped"}}
    end
  end

  describe "forgetting and clearing" do
    test "forgets an agent, and records who did", %{scope: scope} do
      define(scope, "acme/triage", %{"model" => @model})

      assert run!(scope, "agent.forget", %{"agent" => "acme/triage"}) == nil

      assert assert_refused(scope, "agent.read", %{"agent" => "acme/triage"}) == :not_found
      assert assert_refused(scope, "agent.forget", %{"agent" => "acme/triage"}) == :not_found

      assert %{"events" => changes} = run!(scope, "audit.list", %{})

      assert ["wardrik.agent.defined", "wardrik.agent.forgotten"] =
               Enum.map(changes, & &1["type"])

      assert %{"data" => %{"actor" => %{"id" => "acme/@maria"}} = data} = List.last(changes)
      refute Map.has_key?(data, "assumed_by")
    end

    test "records who acted for the principal", %{scope: scope} do
      define(scope, "acme/triage", %{"model" => @model})

      assert run!(%{scope | actor: {:app, "tok_1"}}, "agent.forget", %{"agent" => "acme/triage"}) ==
               nil

      assert %{"events" => changes} = run!(scope, "audit.list", %{})

      assert %{
               "data" => %{
                 "actor" => %{"id" => "acme/@maria"},
                 "assumed_by" => [%{"id" => "app:tok_1"}]
               }
             } = List.last(changes)
    end

    test "empties a conversation, but not while it waits on a person", %{
      wardrik: wardrik,
      scope: scope
    } do
      answers([answer("Hello."), calling([call("call_1", "echo", %{})]), answer("Done.")])

      define(scope, "acme/triage", %{
        "model" => @model,
        "tools" => ["tools"],
        "policy" => "careful"
      })

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      until("wardrik.run.completed")

      assert %{"status" => "idle"} = run!(scope, "agent.clear", %{"agent" => "acme/triage"})

      pid =
        wardrik
        |> Wardrik.agents()
        |> WardrikCore.whereis("acme/triage")

      assert WardrikCore.history(pid) == []

      assert %{"items" => []} = run!(scope, "agent.timeline", %{"agent" => "acme/triage"})

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Echo"})
      until("wardrik.run.interrupted")

      assert assert_refused(scope, "agent.clear", %{"agent" => "acme/triage"}) == :conflict
    end
  end

  describe "model options" do
    @tag model_options: [temperature: 0.9, max_tokens: 100, receive_timeout: 1_000]
    test "gives a model call the definition's options over the host's", %{scope: scope} do
      expect(ReqLLM, :stream_text, fn _model, _messages, opts ->
        assert opts[:temperature] == 0.2
        assert opts[:max_tokens] == 100
        assert opts[:receive_timeout] == 1_000
        assert opts[:stream_idle_timeout] == 30_000
        assert opts[:reasoning_effort] == :low
        {:ok, answer("Hi.")}
      end)

      define(scope, "acme/tuned", %{
        "model" => @model,
        "model_options" => %{
          "temperature" => 0.2,
          "stream_idle_timeout" => 30,
          "reasoning_effort" => "low"
        }
      })

      run!(scope, "agent.ask", %{"agent" => "acme/tuned", "content" => "Hi"})
      until("wardrik.run.completed")
    end

    @tag model_options: [api_key: "sk-test", base_url: "http://127.0.0.1:9", max_retries: 0]
    test "streams through ReqLLM itself, which takes every option Wardrik adds", %{scope: scope} do
      stub(ReqLLM.StreamResponse, :process_stream, fn response, opts ->
        call_original(ReqLLM.StreamResponse, :process_stream, [response, opts])
      end)

      define(scope, "acme/real", %{
        "model" => @model,
        "retries" => %{"attempts" => 0, "on_exhausted" => "fail"}
      })

      run!(scope, "agent.ask", %{"agent" => "acme/real", "content" => "Hi"})

      assert %{"data" => %{"error" => %{"message" => message}}} = until("wardrik.run.failed")
      refute message =~ "unknown options"
      assert message =~ "connection refused"
    end

    test "refuses a definition's option that isn't a safe one", %{scope: scope} do
      for options <- [
            %{"base_url" => "https://example.com"},
            %{"api_key" => "sk-mine"},
            %{"req_http_options" => %{"finch" => "Other"}},
            %{"provider_options" => %{"endpoint" => "https://example.com"}}
          ] do
        assert assert_refused(scope, "agent.define", %{
                 "agent" => "acme/tuned",
                 "model" => @model,
                 "model_options" => options
               }) == :invalid_request
      end
    end
  end

  describe "retries" do
    test "tries a model call that failed again, and says so in the log", %{scope: scope} do
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        case Agent.get_and_update(calls, &{&1, &1 + 1}) do
          0 -> {:error, %ReqLLM.Error.API.Stream{reason: "Stream failed: :timeout"}}
          _later -> {:ok, answer("Here.")}
        end
      end)

      define(scope, "acme/patient", %{"model" => @model, "retries" => %{"max_wait" => 0}})
      run!(scope, "agent.ask", %{"agent" => "acme/patient", "content" => "Hi"})

      assert %{"data" => %{"attempt" => 1, "attempts" => 6, "error" => %{"type" => "Stream"}}} =
               until("wardrik.message.retrying")

      until("wardrik.run.completed")
    end

    test "waits on a person once the tries are spent, and tries again once they approve", %{
      scope: scope
    } do
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        case Agent.get_and_update(calls, &{&1, &1 + 1}) do
          0 -> {:error, %ReqLLM.Error.API.Stream{reason: "Stream failed: :timeout"}}
          _later -> {:ok, answer("Here.")}
        end
      end)

      define(scope, "acme/patient", %{"model" => @model, "retries" => %{"attempts" => 0}})
      run!(scope, "agent.ask", %{"agent" => "acme/patient", "content" => "Hi"})

      assert %{
               "data" => %{
                 "interrupts" => [%{"id" => "model", "reason" => "model_approval"} = asked]
               }
             } =
               until("wardrik.run.interrupted")

      assert asked["message"] =~ "The model failed once"
      run!(scope, "agent.approve", %{"agent" => "acme/patient", "interrupt" => "model"})
      until("wardrik.run.completed")
    end

    test "says why the model failed in plain words, and a cancel drops the question, asleep too",
         %{
           scope: scope
         } do
      {:ok, calls} = Agent.start_link(fn -> 0 end)
      down = %Finch.TransportError{reason: :nxdomain, phase: :connect}
      broke = %ReqLLM.Error.API.Stream{reason: "Stream failed: #{inspect(down)}", cause: down}

      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        case Agent.get_and_update(calls, &{&1, &1 + 1}) do
          0 -> {:error, broke}
          _later -> {:ok, answer("Here.")}
        end
      end)

      define(scope, "acme/patient", %{"model" => @model, "retries" => %{"attempts" => 0}})
      run!(scope, "agent.ask", %{"agent" => "acme/patient", "content" => "Hi"})

      assert %{"data" => %{"interrupts" => [asked]}} = until("wardrik.run.interrupted")
      assert asked["message"] == "The model failed once: non-existing domain. Try again?"

      run!(scope, "agent.stop", %{"agent" => "acme/patient"})
      run!(scope, "agent.cancel", %{"agent" => "acme/patient"})
      run!(scope, "agent.ask", %{"agent" => "acme/patient", "content" => "Again."})

      assert %{"data" => %{"messages" => [%{"parts" => [%{"content" => "Here."}]}]}} =
               until("wardrik.run.completed")

      assert %{"interrupts" => []} = run!(scope, "agent.read", %{"agent" => "acme/patient"})
    end
  end

  describe "compaction" do
    test "summarises an agent's older history before a model call", %{scope: scope} do
      answers([answer("Noted."), answer("You sent a long note."), answer("Done.")])

      define(scope, "acme/notes", %{"model" => @model, "compaction" => %{"window" => 20}})

      note = String.duplicate("x", 100)
      run!(scope, "agent.ask", %{"agent" => "acme/notes", "content" => note})

      until("wardrik.run.completed")

      run!(scope, "agent.ask", %{"agent" => "acme/notes", "content" => "Again."})

      assert %{"data" => %{"messages_before" => 3, "messages_after" => 3}} =
               until("wardrik.conversation.compacted")

      until("wardrik.run.completed")
      assert_receive {:prompted, _first}
      assert_receive {:prompted, _summarising}
      assert_receive {:prompted, messages}
      prompt = Enum.reject(messages, &(&1.role == :system))

      assert [
               %{content: [%{text: "A summary of the earlier conversation" <> _rest}]},
               %{role: :assistant},
               %{role: :user}
             ] = prompt
    end
  end

  describe "triggers" do
    defp trigger_due(wardrik, id, name) do
      store =
        Wardrik.Store.scope(wardrik.store, "wardrik_triggers", format: Wardrik.Triggers.Records)

      key = "triggers/" <> URI.encode_www_form(id) <> "/" <> name
      {record, _vsn} = Wardrik.Store.lookup(store, key)

      past =
        DateTime.utc_now()
        |> DateTime.add(-5)
        |> DateTime.to_iso8601()

      {:ok, _vsn} = Wardrik.Store.put(store, key, %{record | "next_at" => past})
      triggers = Wardrik.triggers(wardrik)
      :ok = Wardrik.Triggers.reconcile(triggers)
    end

    test "gives a defined agent its triggers, and asks it when one comes due, asleep or not", %{
      wardrik: wardrik,
      scope: scope
    } do
      answers([answer("Today's update.")])

      define(scope, "acme/digest", %{
        "model" => @model,
        "triggers" => [%{"every" => "0 9 * * *", "prompt" => "Write it."}]
      })

      triggers = Wardrik.triggers(wardrik)

      assert [{%Wardrik.Triggers.Trigger{name: "trigger-1"}, %DateTime{}}] =
               Wardrik.Triggers.list(triggers, "acme/digest")

      run!(scope, "agent.stop", %{"agent" => "acme/digest"})
      until("wardrik.agent.stopped")

      trigger_due(wardrik, "acme/digest", "trigger-1")

      assert %{"data" => %{"trigger" => %{"name" => "trigger-1"}, "status" => "asked"}} =
               until("wardrik.trigger.fired")

      assert_receive {:prompted, messages}
      assert %{role: :user} = List.last(messages)
      until("wardrik.run.completed")
    end

    test "cancels a turn nobody answered when the next run comes due, with overlap settle", %{
      wardrik: wardrik,
      scope: scope
    } do
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        case Agent.get_and_update(calls, &{&1, &1 + 1}) do
          0 -> {:error, %ReqLLM.Error.API.Stream{reason: "Stream failed: :timeout"}}
          _later -> {:ok, answer("Today's update.")}
        end
      end)

      define(scope, "acme/digest", %{
        "model" => @model,
        "retries" => %{"attempts" => 0},
        "triggers" => [
          %{
            "name" => "weekly",
            "every" => "0 9 * * 1",
            "prompt" => "Write it.",
            "overlap" => "settle"
          }
        ]
      })

      trigger_due(wardrik, "acme/digest", "weekly")
      fire("asked")
      assert_receive {Wardrik.EventLog, _log, %{"type" => "wardrik.run.interrupted"}}

      trigger_due(wardrik, "acme/digest", "weekly")
      fire("asked")
      until("wardrik.run.completed")

      assert %{"interrupts" => []} = run!(scope, "agent.read", %{"agent" => "acme/digest"})
      assert %{"events" => changes} = run!(scope, "audit.list", %{})

      assert %{"data" => %{"agent" => %{"id" => "acme/digest"}, "trigger" => "weekly"}} =
               Enum.find(changes, &(&1["type"] == "wardrik.agent.cancelled"))
    end

    test "skips a run while a turn waits on a person, and leaves the turn waiting", %{
      wardrik: wardrik,
      scope: scope
    } do
      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        {:error, %ReqLLM.Error.API.Stream{reason: "Stream failed: :timeout"}}
      end)

      define(scope, "acme/digest", %{
        "model" => @model,
        "retries" => %{"attempts" => 0},
        "triggers" => [%{"name" => "weekly", "every" => "0 9 * * 1", "prompt" => "Write it."}]
      })

      trigger_due(wardrik, "acme/digest", "weekly")
      fire("asked")
      assert_receive {Wardrik.EventLog, _log, %{"type" => "wardrik.run.interrupted"}}

      trigger_due(wardrik, "acme/digest", "weekly")
      fire("busy")

      assert %{"interrupts" => [_waiting]} =
               run!(scope, "agent.read", %{"agent" => "acme/digest"})
    end

    defp fire(status) do
      assert_receive {Wardrik.EventLog, _log,
                      %{"type" => "wardrik.trigger.fired", "data" => %{"status" => ^status}}}
    end

    test "sets a one-off trigger, says when it runs in its zone, and drops it once it has run",
         %{wardrik: wardrik, scope: scope} do
      answers([answer("Posted.")])
      define(scope, "acme/digest", %{"model" => @model})

      at =
        DateTime.utc_now()
        |> DateTime.add(86_400)
        |> DateTime.truncate(:second)

      local = DateTime.shift_zone!(at, "America/Los_Angeles", Tz.TimeZoneDatabase)

      local_at =
        local
        |> DateTime.to_naive()
        |> NaiveDateTime.to_iso8601()

      assert %{"name" => "launch", "next_at" => next_at} =
               run!(scope, "agent.trigger_set", %{
                 "agent" => "acme/digest",
                 "trigger" => "launch",
                 "at" => local_at,
                 "timezone" => "America/Los_Angeles",
                 "prompt" => "Post it."
               })

      assert next_at == DateTime.to_iso8601(local)

      trigger_due(wardrik, "acme/digest", "launch")
      fire("asked")

      assert_receive {:prompted, messages}

      assert %{role: :user, content: [%{text: "Post it."}, %{text: "(Sent " <> _sent}]} =
               List.last(messages)

      triggers = Wardrik.triggers(wardrik)
      assert Wardrik.Triggers.list(triggers, "acme/digest") == []

      assert {:ok, definition} = Wardrik.Definitions.fetch(wardrik, "acme/digest")
      assert Map.get(definition, "triggers", []) == []
    end

    test "asks an agent with files to follow its prompt_file", %{wardrik: wardrik, scope: scope} do
      answers([answer("Done.")])

      define(scope, "acme/digest", %{
        "model" => @model,
        "tools" => ["files"],
        "triggers" => [
          %{"name" => "heartbeat", "every" => "30m", "prompt_file" => "HEARTBEAT.md"}
        ]
      })

      trigger_due(wardrik, "acme/digest", "heartbeat")

      assert %{"data" => %{"status" => "asked"}} = until("wardrik.trigger.fired")
      assert_receive {:prompted, messages}
      assert %{role: :user, content: [%{text: text} | _]} = List.last(messages)
      assert text =~ "Read HEARTBEAT.md"
      until("wardrik.run.completed")

      assert assert_refused(scope, "agent.trigger_set", %{
               "agent" => "acme/digest",
               "trigger" => "x",
               "every" => "1d",
               "prompt_file" => "../up.md"
             }) == :invalid_request
    end

    test "sets and removes one, keeping the definition in step", %{wardrik: wardrik, scope: scope} do
      define(scope, "acme/digest", %{"model" => @model})

      assert %{"name" => "daily", "every" => "1d"} =
               run!(scope, "agent.trigger_set", %{
                 "agent" => "acme/digest",
                 "trigger" => "daily",
                 "every" => "1d",
                 "prompt" => "Go."
               })

      assert %{"definition" => %{"triggers" => [%{"name" => "daily"}]}} =
               run!(scope, "agent.definition", %{"agent" => "acme/digest"})

      assert %{"name" => "daily"} =
               run!(scope, "agent.trigger_remove", %{
                 "agent" => "acme/digest",
                 "trigger" => "daily"
               })

      triggers = Wardrik.triggers(wardrik)
      assert Wardrik.Triggers.list(triggers, "acme/digest") == []

      assert assert_refused(scope, "agent.trigger_remove", %{
               "agent" => "acme/digest",
               "trigger" => "daily"
             }) ==
               :not_found

      assert assert_refused(scope, "agent.trigger_set", %{
               "agent" => "acme/other",
               "trigger" => "x",
               "every" => "1d",
               "prompt" => "Go."
             }) ==
               :not_found

      assert assert_refused(scope, "agent.trigger_set", %{
               "agent" => "acme/digest",
               "trigger" => "x",
               "every" => "often",
               "prompt" => "Go."
             }) ==
               :invalid_request

      assert %{"events" => changes} = run!(scope, "audit.list", %{})
      assert "wardrik.trigger.set" in Enum.map(changes, & &1["type"])
      assert "wardrik.trigger.removed" in Enum.map(changes, & &1["type"])
    end

    test "says when a run paused its trigger", %{wardrik: wardrik, scope: scope} do
      define(scope, "acme/digest", %{"model" => @model})

      fired = %Wardrik.Triggers.Target.Fired{
        agent: "acme/digest",
        trigger: "daily",
        status: :failed,
        paused: true
      }

      assert :ok = Wardrik.Triggers.Agents.handle_fired(fired, wardrik)

      assert %{"events" => changes} = run!(scope, "audit.list", %{})

      assert %{
               "data" => %{
                 "agent" => %{"id" => "acme/digest"},
                 "trigger" => %{"name" => "daily"},
                 "reason" => "failures"
               }
             } = Enum.find(changes, &(&1["type"] == "wardrik.trigger.paused"))

      assert [%{"subject" => "triggers/daily", "data" => %{"reason" => "failures"}}] =
               agent_events(scope, ["wardrik.trigger.paused"])
    end

    test "pauses and resumes one, and says which are paused", %{scope: scope} do
      define(scope, "acme/digest", %{
        "model" => @model,
        "triggers" => [%{"name" => "daily", "every" => "1d", "prompt" => "Go."}]
      })

      daily = %{"agent" => "acme/digest", "trigger" => "daily"}

      assert %{"name" => "daily", "paused" => %{"at" => _at, "reason" => "requested"}} =
               paused = run!(scope, "agent.trigger_pause", daily)

      refute Map.has_key?(paused, "next_at")
      assert ^paused = run!(scope, "agent.trigger_pause", daily)

      assert %{
               "next_runs" => %{"daily" => nil},
               "paused" => %{"daily" => %{"reason" => "requested"}}
             } = run!(scope, "agent.definition", %{"agent" => "acme/digest"})

      assert %{"name" => "daily", "next_at" => _next_at} =
               run!(scope, "agent.trigger_resume", daily)

      assert %{"paused" => paused_now, "next_runs" => %{"daily" => next_at}} =
               run!(scope, "agent.definition", %{"agent" => "acme/digest"})

      assert paused_now == %{}
      assert next_at

      assert assert_refused(scope, "agent.trigger_pause", %{daily | "trigger" => "weekly"}) ==
               :not_found

      assert %{"events" => changes} = run!(scope, "audit.list", %{})
      types = Enum.map(changes, & &1["type"])
      assert Enum.count(types, &(&1 == "wardrik.trigger.paused")) == 1
      assert Enum.count(types, &(&1 == "wardrik.trigger.resumed")) == 1

      assert [
               %{"type" => "wardrik.trigger.paused", "data" => %{"reason" => "requested"}},
               %{
                 "type" => "wardrik.trigger.resumed",
                 "data" => %{"trigger" => %{"name" => "daily"}}
               }
             ] = agent_events(scope, ["wardrik.trigger.paused", "wardrik.trigger.resumed"])
    end

    defp agent_events(scope, types) do
      %{"events" => events} =
        run!(scope, "agent.events", %{"agent" => "acme/digest", "types" => types})

      events
    end

    test "forgets an agent's triggers with it", %{wardrik: wardrik, scope: scope} do
      define(scope, "acme/digest", %{
        "model" => @model,
        "triggers" => [%{"every" => "1d", "prompt" => "Go."}]
      })

      run!(scope, "agent.forget", %{"agent" => "acme/digest"})

      triggers = Wardrik.triggers(wardrik)
      assert Wardrik.Triggers.list(triggers, "acme/digest") == []
    end

    test "turns away a webhook request it can't prove", %{scope: scope} do
      define(scope, "acme/digest", %{
        "model" => @model,
        "triggers" => [
          %{"name" => "issues", "webhook" => %{"secret" => "${HOOK}"}, "prompt" => "Triage it."}
        ]
      })

      request = %{
        "agent" => "acme/digest",
        "trigger" => "issues",
        "body" => "{}",
        "headers" => %{}
      }

      assert assert_refused(scope, "hook.deliver", request) == :not_found

      assert assert_refused(scope, "hook.deliver_with_secret", Map.put(request, "secret", "nope")) ==
               :not_found

      assert assert_refused(scope, "hook.deliver", %{request | "trigger" => "missing"}) ==
               :not_found
    end
  end

  describe "calls" do
    setup %{scope: scope} do
      answers([calling([call("call_1", "block", %{})]), answer("Done.")])
      define(scope, "acme/triage", %{"model" => @model, "tools" => ["block"]})
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Block"})
      assert_receive {:running, "call_1", tool}
      until("wardrik.tool_call.started")
      %{tool: tool}
    end

    test "lists the calls an agent runs, and stops one", %{scope: scope, tool: tool} do
      assert %{"calls" => [%{"id" => "call_1", "name" => "block", "elapsed_ms" => elapsed}]} =
               run!(scope, "agent.calls", %{"agent" => "acme/triage"})

      assert elapsed >= 0

      ref = Process.monitor(tool)
      assert run!(scope, "agent.kill", %{"agent" => "acme/triage", "call" => "call_1"}) == nil
      assert_receive {:DOWN, ^ref, :process, _pid, :killed}

      assert %{"data" => %{"status" => "error"}} = until("wardrik.tool_call.completed")
      until("wardrik.run.completed")

      assert assert_refused(scope, "agent.kill", %{"agent" => "acme/triage", "call" => "call_1"}) ==
               :not_found
    end

    test "lists no calls once the agent sleeps, and leaves it asleep", %{scope: scope} do
      run!(scope, "agent.stop", %{"agent" => "acme/triage"})
      until("wardrik.agent.stopped")

      assert %{"calls" => []} = run!(scope, "agent.calls", %{"agent" => "acme/triage"})
      assert %{"status" => "asleep"} = run!(scope, "agent.read", %{"agent" => "acme/triage"})
    end

    test "cancels and forgets the agents it names", %{scope: scope} do
      assert %{"cancelled" => ["acme/triage"]} =
               run!(scope, "agents.cancel", %{"agents" => ["acme/triage"]})

      until("wardrik.run.cancelled")

      assert %{"forgotten" => ["acme/triage"], "kept" => [], "failed" => []} =
               run!(scope, "agents.forget", %{"agents" => ["acme/triage"]})

      assert %{"agents" => []} = run!(scope, "agents.list", %{})
    end
  end
end
