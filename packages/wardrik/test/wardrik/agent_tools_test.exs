defmodule Wardrik.AgentToolsTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Test.Allow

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
          {Wardrik.Test.Authorizer,
           test: self(), decide: Map.get(context, :decide, &Allow.authorize(&1, []))},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        store: store,
        policies: [relay: [allow_after: %{"outside" => ["agent_ask"]}]]
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{fake: fake, scope: owner(wardrik), wardrik: wardrik}
  end

  # Answers by what the last message says, since two agents' turns run at once.
  defp model(fake, script) do
    {:ok, steps} = Agent.start_link(fn -> script end)
    test = self()

    Wardrik.Testing.Model.answer(fake, fn request ->
      messages = Wardrik.Testing.Model.messages(request)
      said = text(List.last(messages))
      send(test, {:prompted, said})
      Agent.get_and_update(steps, &step(&1, said))
    end)
  end

  defp step(script, said) do
    {key, response} = Enum.find(script, fn {key, _response} -> String.contains?(said, key) end)
    {response, List.keydelete(script, key, 0)}
  end

  defp text(%{content: content}) when is_list(content),
    do: Enum.map_join(content, &to_string(Map.get(&1, :text, "")))

  defp text(_message), do: ""

  defp define(scope, id, definition),
    do: run!(scope, "agent.define", Map.put(definition, "agent", id))

  test "defines a worker, asks it, and hears its answer back", %{fake: fake, scope: scope} do
    model(fake, [
      {"Watch the feed",
       calling([
         call("c1", "agent_define", %{
           "agent" => "acme/watcher",
           "definition" => %{"model" => @model, "instructions" => "Watch."}
         })
       ])},
      {"\"id\"",
       calling([
         call("c2", "agent_ask", %{"agent" => "acme/watcher", "content" => "What's new?"})
       ])},
      {"msg_", answer("I asked the watcher.")},
      {"What's new?", answer("Two posts.")},
      {"From agent acme/watcher", answer("The watcher found two posts.")}
    ])

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*"],
      "policy" => %{"allow" => ["agent_ask"], "budget" => %{"tokens" => 100_000, "per" => "day"}}
    })

    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Watch the feed"})
    until("wardrik.run.interrupted")

    assert %{"interrupts" => [%{"id" => "c1", "name" => "agent_define"}]} =
             run!(scope, "agent.read", %{"agent" => "acme/front"})

    run!(scope, "agent.approve", %{"agent" => "acme/front", "interrupt" => "c1"})

    assert_receive {:prompted,
                    "From agent acme/watcher:\nIn answer to your message msg_" <> rest},
                   5_000

    assert rest =~ "Two posts."

    assert_received {:authorize,
                     %{
                       principal: %{id: "acme"},
                       actor: {:agent, "acme/watcher"},
                       action: "agent.ask",
                       resource: {:agent, "acme/front"}
                     }}

    assert %{"definition" => %{"instructions" => "Watch."}} =
             run!(scope, "agent.definition", %{"agent" => "acme/watcher"})

    wardrik = Wardrik.Instance.fetch!(scope.wardrik)
    assert %{"budget" => _budget} = Wardrik.Definitions.boundary(wardrik, "acme/watcher")
  end

  test "reads agents freely, and changes their triggers only once allowed", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [
      {"Look around",
       calling([
         call("r1", "agents_list", %{}),
         call("r2", "agent_read", %{"agent" => "acme/worker"}),
         call("r3", "agent_definition_read", %{"agent" => "acme/@jon/notes"}),
         call("r4", "self_definition_read", %{})
       ])},
      {"\"missing\"", answer("Seen.")},
      {"Schedule",
       calling([
         call("t1", "agent_trigger_set", %{
           "agent" => "acme/worker",
           "trigger" => "daily",
           "every" => "1d",
           "prompt" => "Go."
         }),
         call("t2", "self_trigger_set", %{
           "trigger" => "mine",
           "every" => "1h",
           "prompt" => "Me."
         })
       ])},
      {"\"mine\"",
       calling([
         call("t3", "agent_trigger_remove", %{"agent" => "acme/worker", "trigger" => "daily"}),
         call("t4", "self_trigger_remove", %{"trigger" => "mine"}),
         call("t5", "self_read", %{})
       ])},
      {"\"status\"", answer("Done.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})
    define(scope, "acme/@jon/notes", %{"model" => @model})

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*", "self/*"],
      "policy" => %{
        "allow" => [
          "agent_trigger_set",
          "self_trigger_set",
          "agent_trigger_remove",
          "self_trigger_remove"
        ]
      }
    })

    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Look around"})
    until("wardrik.run.completed")

    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Schedule it"})
    until("wardrik.run.completed")

    assert %{"definition" => %{"triggers" => []}} =
             run!(scope, "agent.definition", %{"agent" => "acme/worker"})
  end

  test "schedules a message to itself or another agent, once or every so often", %{
    fake: fake,
    scope: scope
  } do
    at =
      DateTime.utc_now()
      |> DateTime.add(86_400)
      |> DateTime.truncate(:second)

    local =
      at
      |> DateTime.shift_zone!("Europe/Berlin", Tz.TimeZoneDatabase)
      |> DateTime.to_naive()

    model(fake, [
      {"Plan the week",
       calling([
         call("s1", "self_schedule", %{
           "at" => NaiveDateTime.to_iso8601(local),
           "timezone" => "Europe/Berlin",
           "prompt" => "Post the launch."
         }),
         call("s2", "agent_schedule", %{
           "agent" => "acme/worker",
           "name" => "standup",
           "every" => "0 9 * * 1-5",
           "prompt" => "Sum up yesterday."
         }),
         call("s3", "self_schedule", %{"prompt" => "Nothing to say when."})
       ])},
      {"a trigger has every, at, or a webhook", answer("Planned.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*", "self/*"],
      "policy" => %{"allow" => ["self_schedule", "agent_schedule"]}
    })

    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Plan the week"})
    until("wardrik.run.completed")

    triggers =
      scope.wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.triggers()

    assert [{%Wardrik.Triggers.Trigger{name: "schedule-" <> _made_up, overlap: :queue}, ^at}] =
             Wardrik.Triggers.list(triggers, "acme/front")

    assert %{"definition" => %{"triggers" => [%{"name" => "standup", "every" => "0 9 * * 1-5"}]}} =
             run!(scope, "agent.definition", %{"agent" => "acme/worker"})
  end

  test "a follow-up it schedules itself from a conversation answers in that conversation", %{
    fake: fake,
    scope: scope
  } do
    at =
      DateTime.utc_now()
      |> DateTime.add(86_400)
      |> DateTime.truncate(:second)

    model(fake, [
      {"Follow up tomorrow",
       calling([
         call("s1", "self_schedule", %{
           "name" => "follow-up",
           "at" => DateTime.to_iso8601(at),
           "prompt" => "Check the launch."
         })
       ])},
      {"follow-up", answer("Scheduled.")},
      {"Check the launch.", answer("Launch went fine.")}
    ])

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["self/*"],
      "policy" => %{"allow" => ["self_schedule"]}
    })

    run!(scope, "agent.ask", %{
      "agent" => "acme/front",
      "conversation" => "C1",
      "content" => "Follow up tomorrow"
    })

    until("wardrik.run.completed")

    wardrik = Wardrik.Instance.fetch!(scope.wardrik)
    triggers = Wardrik.triggers(wardrik)

    assert [{%Wardrik.Triggers.Trigger{name: "follow-up", ask_in: "C1"}, ^at}] =
             Wardrik.Triggers.list(triggers, "acme/front")

    assert %{"definition" => %{"triggers" => [%{"ask_in" => "C1"}]}} =
             run!(scope, "agent.definition", %{"agent" => "acme/front"})

    ask = %Wardrik.Triggers.Target.Ask{
      agent: "acme/front",
      prompt: "Check the launch.",
      trigger: "follow-up",
      overlap: :queue,
      conversation: "C1"
    }

    assert :asked = Wardrik.Triggers.Agents.ask(ask, wardrik)
    assert %{"conversation" => "C1"} = until("wardrik.run.completed")
  end

  test "a trigger it sets from a conversation with history clear doesn't answer there", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [
      {"Check the queue every hour",
       calling([
         call("s1", "self_schedule", %{
           "name" => "sweep",
           "every" => "1h",
           "prompt" => "Check the queue.",
           "history" => "clear"
         })
       ])},
      {"sweep", answer("Scheduled.")}
    ])

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["self/*"],
      "policy" => %{"allow" => ["self_schedule"]}
    })

    run!(scope, "agent.ask", %{
      "agent" => "acme/front",
      "conversation" => "C1",
      "content" => "Check the queue every hour"
    })

    until("wardrik.run.completed")

    wardrik = Wardrik.Instance.fetch!(scope.wardrik)
    triggers = Wardrik.triggers(wardrik)

    assert [{%Wardrik.Triggers.Trigger{name: "sweep", history: :clear, ask_in: nil}, _next}] =
             Wardrik.Triggers.list(triggers, "acme/front")
  end

  test "brings back an answer that came while it wasn't running", %{fake: fake, scope: scope} do
    model(fake, [
      {"Ask the worker",
       calling([call("a1", "agent_ask", %{"agent" => "acme/worker", "content" => "Sum 2 and 2"})])},
      {"msg_", answer("Asked.")},
      {"Sum 2 and 2", answer("4")},
      {"From agent acme/worker", answer("It's 4.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*"],
      "policy" => %{"allow" => ["agent_ask"]}
    })

    followers = Module.concat(scope.wardrik, Followers)
    :ok = Supervisor.terminate_child(followers, Wardrik.Delegation)
    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Ask the worker"})

    assert_receive {Wardrik.EventLog, {"acme/worker", nil}, %{"type" => "wardrik.run.completed"}},
                   5_000

    refute_received {:prompted, "From agent" <> _rest}

    {:ok, _pid} = Supervisor.restart_child(followers, Wardrik.Delegation)

    assert_receive {:prompted, "From agent acme/worker:\nIn answer to your message msg_" <> rest},
                   5_000

    assert rest =~ "4"
  end

  test "answers after the deployment restarts", %{fake: fake, scope: scope, wardrik: wardrik} do
    model(fake, [
      {"Ask the worker",
       calling([call("a1", "agent_ask", %{"agent" => "acme/worker", "content" => "Sum 2 and 2"})])},
      {"msg_", answer("Asked.")},
      {"Sum 2 and 2", answer("4")},
      {"From agent acme/worker", answer("It's 4.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*"],
      "policy" => %{"allow" => ["agent_ask"]}
    })

    followers = Module.concat(scope.wardrik, Followers)
    :ok = Supervisor.terminate_child(followers, Wardrik.Delegation)
    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Ask the worker"})

    for agent <- ["acme/worker", "acme/front"],
        do:
          assert_receive(
            {Wardrik.EventLog, {^agent, nil}, %{"type" => "wardrik.run.completed"}},
            5_000
          )

    :ok = stop_supervised(Wardrik)
    refute_received {:prompted, "From agent" <> _rest}
    start_supervised!({Wardrik, wardrik})

    assert_receive {:prompted, "From agent acme/worker:\nIn answer to your message msg_" <> rest},
                   10_000

    assert rest =~ "4"
  end

  test "answers a question in the run that runs it again after the first run's node stopped", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [{"From agent acme/worker", answer("It's 4.")}])
    define(scope, "acme/worker", %{"model" => @model})
    define(scope, "acme/front", %{"model" => @model})

    :ok =
      Wardrik.Delegation.record_ask(scope.wardrik,
        asker: {"acme/front", nil},
        agent: "acme/worker",
        message: "msg_1"
      )

    delegation = Wardrik.Delegation.name(scope.wardrik)

    for event <- [
          worker_event("wardrik.run.started", %{"id" => "run_1", "message_ids" => ["msg_1"]}),
          worker_event("wardrik.run.started", %{"id" => "run_2", "message_ids" => ["msg_1"]}),
          worker_event("wardrik.run.completed", %{"id" => "run_2"}, %{
            "messages" => [
              %{"role" => "assistant", "parts" => [%{"type" => "text", "content" => "4"}]}
            ]
          })
        ],
        do: GenServer.cast(delegation, {:event, event})

    assert_receive {:prompted,
                    "From agent acme/worker:\nIn answer to your message msg_1:\n4" <> _sent},
                   5_000

    assert [] = delegation_keys(scope)
  end

  test "forgets a question it couldn't send", %{fake: fake, scope: scope} do
    model(fake, [
      {"Ask the missing agent",
       calling([call("a1", "agent_ask", %{"agent" => "acme/missing", "content" => "Hello?"})])},
      {"", answer("It isn't there.")}
    ])

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*"],
      "policy" => %{"allow" => ["agent_ask"]}
    })

    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Ask the missing agent"})
    until("wardrik.run.completed")

    assert [] = delegation_keys(scope)
  end

  defp delegation_keys(scope) do
    wardrik = Wardrik.Instance.fetch!(scope.wardrik)

    wardrik.store
    |> Wardrik.Store.scope("wardrik")
    |> Wardrik.Store.keys("delegation/")
  end

  defp worker_event(type, run, data \\ %{}) do
    Wardrik.Event.from_json(%{
      "id" => "evt_" <> run["id"],
      "type" => type,
      "source" => "test",
      "specversion" => "1.0",
      "agent" => "acme/worker",
      "data" => Map.put(data, "run", run)
    })
  end

  test "an agent's run sends delegation its start and its end, and no other event", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [{"Hello", answer("Hi there.")}])
    define(scope, "acme/worker", %{"model" => @model})

    delegation =
      scope.wardrik
      |> Wardrik.Delegation.name()
      |> Process.whereis()

    1 = :erlang.trace(delegation, true, [:receive])
    run!(scope, "agent.ask", %{"agent" => "acme/worker", "content" => "Hello"})
    received = receive_until_end(delegation, [])
    1 = :erlang.trace(delegation, false, [:receive])

    assert [] = for({Wardrik.EventLog, _log, _event} = message <- received, do: message)

    assert ["wardrik.run.started", "wardrik.run.completed"] =
             for({:"$gen_cast", {:event, %Wardrik.Event{type: type}}} <- received, do: type)
  end

  defp receive_until_end(pid, received) do
    receive do
      {:trace, ^pid, :receive,
       {:"$gen_cast", {:event, %Wardrik.Event{type: "wardrik.run.completed"}}} = message} ->
        Enum.reverse([message | received])

      {:trace, ^pid, :receive, message} ->
        receive_until_end(pid, [message | received])
    after
      5_000 -> Enum.reverse(received)
    end
  end

  test "sends an answer again when the asking agent can't take it yet", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [
      {"Ask the worker",
       calling([call("a1", "agent_ask", %{"agent" => "acme/worker", "content" => "Sum 2 and 2"})])},
      {"msg_", answer("Asked.")},
      {"Sum 2 and 2", answer("4")},
      {"From agent acme/worker", answer("It's 4.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*"],
      "policy" => %{"allow" => ["agent_ask"]}
    })

    delegation =
      scope.wardrik
      |> Wardrik.Delegation.name()
      |> Process.whereis()

    {:ok, tries} = Agent.start_link(fn -> 0 end)
    Mimic.allow(WardrikCore, self(), delegation)

    stub(WardrikCore, :ask, fn
      pid, text, %{id: "answer_" <> _id} = metadata ->
        refuse_first(tries, pid, text, metadata)

      pid, text, metadata ->
        call_original(WardrikCore, :ask, [pid, text, metadata])
    end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Ask the worker"})

        assert_receive {:prompted,
                        "From agent acme/worker:\nIn answer to your message msg_" <> _rest},
                       10_000
      end)

    assert log =~ "acme/worker couldn't send its answer to acme/front yet, and tries again"
    assert Agent.get(tries, & &1) == 2
  end

  defp refuse_first(tries, pid, text, metadata) do
    case Agent.get_and_update(tries, &{&1, &1 + 1}) do
      0 -> exit({:timeout, {GenServer, :call, [pid]}})
      _later -> call_original(WardrikCore, :ask, [pid, text, metadata])
    end
  end

  test "a message an agent sends carries what its run had read, and so does the answer", %{
    fake: fake,
    scope: scope
  } do
    model(fake, [
      {"Ask the worker",
       calling([call("a1", "agent_ask", %{"agent" => "acme/worker", "content" => "Sum 2 and 2"})])},
      {"msg_", answer("Asked.")},
      {"Sum 2 and 2", answer("4")},
      {"From agent acme/worker", answer("It's 4.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})

    define(scope, "acme/front", %{"model" => @model, "tools" => ["agents/*"], "policy" => "relay"})

    run!(%{scope | labels: ["outside"]}, "agent.ask", %{
      "agent" => "acme/front",
      "content" => "Ask the worker"
    })

    assert_receive {:prompted, "From agent acme/worker" <> _rest}, 5_000

    for _turn <- 1..2,
        do:
          assert_receive(
            {Wardrik.EventLog, {"acme/front", nil}, %{"type" => "wardrik.run.completed"}}
          )

    assert [%{metadata: %{labels: ["outside"]}} | _rest] = history(scope, "acme/worker")

    answer =
      scope
      |> history("acme/front")
      |> Enum.find(fn message ->
        id = to_string(message.metadata[:id])
        String.starts_with?(id, "answer_")
      end)

    assert %{metadata: %{labels: ["outside"]}} = answer
  end

  defp history(scope, id) do
    wardrik = Wardrik.Instance.fetch!(scope.wardrik)

    wardrik
    |> Wardrik.Operations.Running.whereis(id)
    |> WardrikCore.history()
  end

  test "names agents by their exact IDs, and lists those it may read without conversations", %{
    scope: scope
  } do
    define(scope, "acme/worker", %{"model" => @model, "description" => "worker: triages"})
    define(scope, "acme/@jon/notes", %{"model" => @model})
    define(scope, "globex/other", %{"model" => @model})
    wardrik = Wardrik.Instance.fetch!(scope.wardrik)
    {:ok, _pid} = Wardrik.Operations.Running.ensure_awake(wardrik, {"acme/worker", "C1"})

    context =
      Wardrik.Context.new(
        agent_id: "acme/front",
        conversation: "C1",
        principal: %Wardrik.Principal{id: "acme/@ops"}
      )

    tools = Wardrik.AgentTools.tools(context, wardrik: scope.wardrik, reach: :agents)

    tool = fn name -> Enum.find(tools, &(&1.name == name)) end

    assert {:ok, %{"agents" => listed}} = tool.("agents_list").run.(%{}, nil)

    assert Enum.sort_by(listed, & &1["id"]) == [
             %{"id" => "acme/@jon/notes", "status" => "idle"},
             %{"id" => "acme/worker", "description" => "worker: triages", "status" => "idle"},
             %{"id" => "globex/other", "status" => "idle"}
           ]

    assert_received {:authorize,
                     %{
                       principal: %{id: "acme/@ops"},
                       actor: {:agent, "acme/front"},
                       action: "agent.read",
                       resource: {:agent, "acme/worker"}
                     }}

    assert {:ok, %{"definition" => _definition}} =
             tool.("agent_definition_read").run.(%{agent: "acme/@jon/notes"}, nil)

    assert {:ok, %{"status" => _status}} = tool.("agent_read").run.(%{agent: "acme/worker"}, nil)
    assert {:error, message} = tool.("agent_read").run.(%{agent: "worker"}, nil)
    refute message =~ "acme/worker"

    agent_define = tool.("agent_define")
    assert Wardrik.Tool.annotation(agent_define, :gated)
    agents_list = tool.("agents_list")
    assert Wardrik.Tool.annotation(agents_list, :read_only)
  end

  test "can't use its tools where it acts for no one" do
    context = Wardrik.Context.new(agent_id: "acme/front")
    [tool | _rest] = Wardrik.AgentTools.tools(context, wardrik: :anywhere, reach: :agents)

    assert tool.run.(%{}, nil) ==
             {:error, "acme/front acts for no one, so it can't reach other agents."}
  end

  def no_agents(%{actor: {:agent, _id}, action: "agent.read"}), do: {:error, :forbidden}
  def no_agents(request), do: Allow.authorize(request, [])

  @tag decide: &__MODULE__.no_agents/1
  test "acts for its resolved principal, as itself, so an authorizer can refuse an agent what its principal may do",
       %{fake: fake, scope: scope} do
    model(fake, [
      {"Look", calling([call("r1", "agent_read", %{"agent" => "acme/worker"})])},
      {"may not", answer("Refused.")}
    ])

    define(scope, "acme/worker", %{"model" => @model})
    define(scope, "acme/front", %{"model" => @model, "tools" => ["agents/*"]})
    run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Look"})

    until("wardrik.run.completed")

    assert_received {:authorize,
                     %{
                       principal: %{id: "acme"},
                       actor: {:agent, "acme/front"},
                       action: "agent.read",
                       resource: {:agent, "acme/worker"}
                     }}

    acme = Wardrik.as(scope.wardrik, "acme")

    assert %{"agent" => %{"id" => "acme/worker"}} =
             run!(acme, "agent.read", %{"agent" => "acme/worker"})
  end

  def no_answers(%{actor: {:agent, "acme/worker"}, action: "agent.ask"}), do: {:error, :forbidden}
  def no_answers(request), do: Allow.authorize(request, [])

  @tag decide: &__MODULE__.no_answers/1
  test "logs an answer that the asked agent may not send", %{fake: fake, scope: scope} do
    model(fake, [
      {"Ask the worker",
       calling([call("a1", "agent_ask", %{"agent" => "acme/worker", "content" => "Sum 2 and 2"})])},
      {"msg_", answer("Asked.")},
      {"Sum 2 and 2", answer("4")}
    ])

    define(scope, "acme/worker", %{"model" => @model})

    define(scope, "acme/front", %{
      "model" => @model,
      "tools" => ["agents/*"],
      "policy" => %{"allow" => ["agent_ask"]}
    })

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        run!(scope, "agent.ask", %{"agent" => "acme/front", "content" => "Ask the worker"})

        assert_receive {:authorize, %{actor: {:agent, "acme/worker"}, action: "agent.ask"}},
                       5_000

        scope.wardrik
        |> Wardrik.Delegation.name()
        |> :sys.get_state()
      end)

    assert log =~ "acme/worker couldn't send its answer to acme/front"
  end
end
