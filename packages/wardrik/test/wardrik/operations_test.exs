defmodule Wardrik.OperationsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.EventLog.Cursor
  alias Wardrik.Operations.Privacy
  alias Wardrik.Operations.Visible
  setup :start_wardrik

  setup %{wardrik: wardrik} do
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{scope: owner(wardrik)}
  end

  defp answers(fake, responses), do: Wardrik.Testing.Model.answer(fake, responses)

  describe "talking to an agent" do
    test "asks, and reads back what it did", %{fake: fake, wardrik: wardrik, scope: scope} do
      answers(fake, [answer("Nothing's on fire.")])
      start_agent(wardrik, "acme/triage")

      %{"message" => %{"id" => "msg_1", "cursor" => cursor}} =
        run!(scope, "agent.ask", %{"agent" => "acme/triage", "id" => "msg_1", "content" => "Hi"})

      until("wardrik.run.completed")

      assert %{"status" => "idle", "pending" => 0, "interrupts" => []} =
               run!(scope, "agent.read", %{"agent" => "acme/triage"})

      %{"events" => events} =
        run!(scope, "agent.events", %{
          "agent" => "acme/triage",
          "after" => cursor,
          "types" => ["wardrik.run.completed"]
        })

      assert [%{"type" => "wardrik.run.completed"}] = events

      assert %{"items" => [%{"kind" => "user", "text" => "Hi"}, %{"kind" => "run"} = run]} =
               run!(scope, "agent.timeline", %{"agent" => "acme/triage"})

      assert %{"status" => "completed", "steps" => [%{"text" => "Nothing's on fire."}]} = run

      assert %{"items" => [%{"kind" => "run", "id" => newest}], "more" => true} =
               run!(scope, "agent.timeline", %{"agent" => "acme/triage", "limit" => 1})

      assert %{"items" => [%{"kind" => "user"}], "more" => false} =
               run!(scope, "agent.timeline", %{
                 "agent" => "acme/triage",
                 "limit" => 1,
                 "before" => newest
               })

      assert %{"runs" => [%{"status" => "completed"}], "totals" => %{"runs" => 1}} =
               run!(scope, "agent.runs", %{"agent" => "acme/triage"})
    end

    test "reads the runs of one conversation, or of all of them", %{
      fake: fake,
      wardrik: wardrik,
      scope: scope
    } do
      answers(fake, [answer("One."), answer("Two.")])
      start_agent(wardrik, "acme/triage")
      start_agent(wardrik, "acme/triage", conversation: "ana")

      for conversation <- [nil, "ana"] do
        ask = %{"agent" => "acme/triage", "content" => "Hi", "conversation" => conversation}
        run!(scope, "agent.ask", Map.reject(ask, &is_nil(elem(&1, 1))))
        until("wardrik.run.completed")
      end

      assert %{"runs" => [%{"conversation" => nil}], "totals" => %{"runs" => 1}} =
               run!(scope, "agent.runs", %{"agent" => "acme/triage"})

      assert %{"runs" => [%{"conversation" => "ana"}], "totals" => %{"runs" => 1}} =
               run!(scope, "agent.runs", %{"agent" => "acme/triage", "conversation" => "ana"})

      all = %{"agent" => "acme/triage", "all_conversations" => true}

      assert %{"runs" => runs, "totals" => %{"runs" => 2}} = run!(scope, "agent.runs", all)
      assert Enum.map(runs, & &1["conversation"]) == ["ana", nil]
    end

    test "reads its newest events first, and pages back before a cursor", %{
      fake: fake,
      wardrik: wardrik,
      scope: scope
    } do
      answers(fake, [answer("One."), answer("Two.")])
      start_agent(wardrik, "acme/triage")

      for content <- ["Hi", "Again"] do
        run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => content})
        until("wardrik.run.completed")
      end

      %{"events" => all} = run!(scope, "agent.events", %{"agent" => "acme/triage"})
      newest = %{"agent" => "acme/triage", "order" => "newest", "limit" => 3}

      first_page = run!(scope, "agent.events", newest)

      paged =
        Stream.unfold(first_page, fn
          %{"events" => []} ->
            nil

          %{"events" => events, "next" => before} ->
            {events, run!(scope, "agent.events", Map.put(newest, "before", before))}
        end)

      pages = Enum.to_list(paged)

      assert List.flatten(pages) == Enum.reverse(all)
      assert Enum.all?(pages, &(Enum.count_until(&1, 4) <= 3))

      assert %{"events" => [latest]} =
               run!(scope, "events.list", %{
                 "agents" => ["acme/triage"],
                 "order" => "newest",
                 "limit" => 1
               })

      assert latest == List.last(all)

      assert assert_refused(scope, "agent.events", Map.put(newest, "after", "x")) ==
               :invalid_request

      assert assert_refused(scope, "agent.events", %{"agent" => "acme/triage", "before" => "x"}) ==
               :invalid_request
    end

    test "takes a message as parts", %{fake: fake, wardrik: wardrik, scope: scope} do
      answers(fake, [answer("Hello.")])
      start_agent(wardrik, "acme/triage")

      parts = [%{"type" => "text", "content" => "Hi"}, %{"type" => "text", "content" => "there"}]

      %{"message" => %{"id" => "msg_" <> _}} =
        run!(scope, "agent.ask", %{"agent" => "acme/triage", "parts" => parts})

      %{"data" => %{"message" => message}} = until("wardrik.message.created")
      assert [%{"content" => "Hi\n\nthere"}] = message["parts"]
    end

    test "follows an agent's log from a cursor", %{fake: fake, wardrik: wardrik, scope: scope} do
      answers(fake, [answer("Hello.")])
      start_agent(wardrik, "acme/triage")

      %{"message" => %{"cursor" => cursor}} =
        run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})

      {:ok, stream} =
        Wardrik.stream(scope, "agent.events", %{
          "agent" => "acme/triage",
          "after" => cursor,
          "types" => ["wardrik.run.completed"]
        })

      assert [{%{"type" => "wardrik.run.completed"}, next}] = Enum.take(stream, 1)

      assert %{"events" => []} =
               run!(scope, "agent.events", %{"agent" => "acme/triage", "after" => next})
    end

    test "streams its timeline: the newest page, then what each change touches", %{
      fake: fake,
      wardrik: wardrik,
      scope: scope
    } do
      answers(fake, [answer("One."), answer("Two.")])
      start_agent(wardrik, "acme/triage")
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})
      until("wardrik.run.completed")

      {:ok, stream} =
        Wardrik.stream(scope, "agent.timeline", %{"agent" => "acme/triage", "limit" => 1})

      test = self()
      start_supervised!({Task, fn -> Enum.each(stream, &send(test, {:timeline, &1})) end})

      assert_receive {:timeline,
                      {%{
                         "items" => [%{"kind" => "run", "status" => "completed"}],
                         "more" => true
                       }, nil}}

      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Again"})

      assert_receive {:timeline, {%{"items" => [%{"kind" => "user", "text" => "Again"}]}, nil}}
      assert_receive {:timeline, {%{"delta" => %{"message" => _id, "text" => "Two."}}, nil}}

      assert_receive {:timeline,
                      {%{
                         "items" => [
                           %{
                             "kind" => "run",
                             "status" => "completed",
                             "steps" => [%{"text" => "Two."}]
                           }
                         ]
                       }, nil}}

      cleared = {"conversation.cleared", "agents/acme/triage", %{"messages_before" => 4}}

      :ok =
        wardrik
        |> Wardrik.events()
        |> Wardrik.EventLog.append({"acme/triage", nil}, cleared)

      assert_receive {:timeline, {%{"items" => [], "cleared" => true}, nil}}
    end

    test "stops what it's doing", %{fake: fake, wardrik: wardrik, scope: scope} do
      answers(fake, [calling([call("call_1", "echo", %{"text" => "hi"})])])
      start_agent(wardrik, "acme/triage")
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Echo hi"})
      until("wardrik.run.interrupted")

      assert run!(scope, "agent.cancel", %{"agent" => "acme/triage"}) == nil
      until("wardrik.run.cancelled")
      assert run!(scope, "agent.cancel", %{"agent" => "acme/triage"}) == nil
    end
  end

  test "shows a stopped agent running nothing, and keeps the calls it waits on until it starts again",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    events = Wardrik.events(wardrik)

    answers(fake, [
      calling([call("call_1", "block", %{})]),
      calling([call("call_2", "echo", %{"text" => "hi"})])
    ])

    {:ok, _agent} =
      Wardrik.start_agent(wardrik,
        agent_id: "acme/triage",
        model: "anthropic:claude-haiku-4-5",
        capabilities: [{Wardrik.Test.Blocking, self()}]
      )

    run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Block"})
    assert_receive {:running, "call_1", _pid}
    until("wardrik.tool_call.started")

    assert %{"doing" => [%{"type" => "wardrik.tool_call.started"}]} =
             Wardrik.EventLog.activity(events, {"acme/triage", nil})

    run!(scope, "agent.stop", %{"agent" => "acme/triage"})
    until("wardrik.agent.stopped")

    assert %{"doing" => []} = Wardrik.EventLog.activity(events, {"acme/triage", nil})

    assert [%{"id" => "acme/triage", "status" => "asleep"}] =
             run!(scope, "agents.list", %{})["agents"]

    ask = %{"agent" => "acme/triage", "conversation" => "ana"}
    start_agent(wardrik, "acme/triage", conversation: "ana")
    run!(scope, "agent.ask", Map.put(ask, "content", "Echo hi"))
    until("wardrik.run.interrupted")
    run!(scope, "agent.stop", ask)
    until("wardrik.agent.stopped")

    assert %{"doing" => [%{"interrupts" => [%{"id" => "call_2"}]}]} =
             Wardrik.EventLog.activity(events, {"acme/triage", "ana"})

    start_agent(wardrik, "acme/triage", conversation: "ana")
    until("wardrik.agent.started")

    assert %{"status" => "parked", "interrupts" => [%{"id" => "call_2"}]} =
             run!(scope, "agent.read", ask)
  end

  test "an agent stopped during a call it was let run waits on that call again, and says so",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    answers(fake, [calling([call("call_1", "block", %{})]), answer("Done.")])
    start_agent(wardrik, "acme/triage", capabilities: [{Wardrik.Test.Blocking, self()}])
    run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Block"})
    until("wardrik.run.interrupted")
    run!(scope, "agent.approve", %{"agent" => "acme/triage", "interrupt" => "call_1"})
    assert_receive {:running, "call_1", _pid}
    run!(scope, "agent.stop", %{"agent" => "acme/triage"})
    until("wardrik.agent.stopped")

    start_agent(wardrik, "acme/triage", capabilities: [{Wardrik.Test.Blocking, self()}])
    until("wardrik.agent.started")
    until("wardrik.run.interrupted")
    run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Still there?"})

    assert %{"interrupts" => [%{"interrupt" => %{"id" => "call_1"}}]} =
             run!(scope, "interrupts.list", %{})

    assert %{"status" => "parked", "pending" => 1, "interrupts" => [%{"id" => "call_1"}]} =
             run!(scope, "agent.read", %{"agent" => "acme/triage"})

    run!(scope, "agent.approve", %{"agent" => "acme/triage", "interrupt" => "call_1"})
    assert_receive {:running, "call_1", tool}
    send(tool, :release)
    until("wardrik.run.completed")
  end

  test "waits on each call until it's decided, in any order", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    calls = [
      call("call_1", "echo", %{"text" => "one"}),
      call("call_2", "echo", %{"text" => "two"})
    ]

    answers(fake, [calling(calls), answer("Done.")])
    start_agent(wardrik, "acme/triage")
    run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Echo twice"})
    until("wardrik.run.interrupted")

    run!(scope, "agent.approve", %{"agent" => "acme/triage", "interrupt" => "call_2"})
    until("wardrik.run.interrupted")

    assert %{"status" => "parked", "interrupts" => [%{"id" => "call_1"}]} =
             run!(scope, "agent.read", %{"agent" => "acme/triage"})

    assert assert_refused(scope, "agent.deny", %{
             "agent" => "acme/triage",
             "interrupt" => "call_2"
           }) ==
             :conflict

    run!(scope, "agent.approve", %{"agent" => "acme/triage", "interrupt" => "call_1"})
    until("wardrik.run.completed")

    assert %{"status" => "idle", "interrupts" => []} =
             run!(scope, "agent.read", %{"agent" => "acme/triage"})
  end

  test "the audit records who decided each call, and who acted for them", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    calls = [
      call("call_1", "echo", %{"text" => "one"}),
      call("call_2", "echo", %{"text" => "two"})
    ]

    answers(fake, [calling(calls), answer("Done.")])
    start_agent(wardrik, "acme/triage")
    talk = %{"agent" => "acme/triage"}
    run!(scope, "agent.ask", Map.put(talk, "content", "Echo twice"))
    until("wardrik.run.interrupted")

    app = %{scope | actor: {:app, "tok_1"}}
    denial = Map.merge(talk, %{"interrupt" => "call_2", "reason" => "Private."})
    run!(app, "agent.approve", Map.merge(talk, %{"interrupt" => "call_1", "note" => "Private."}))
    until("wardrik.run.interrupted")
    run!(scope, "agent.deny", denial)
    until("wardrik.run.completed")
    assert assert_refused(scope, "agent.deny", denial) == :conflict

    %{"events" => changes} = run!(scope, "audit.list", %{})
    decided = Enum.filter(changes, &(&1["type"] == "wardrik.interrupt.decided"))
    actor = %{"id" => "acme/@maria", "name" => "Maria"}
    about = %{"agent" => %{"id" => "acme/triage"}, "actor" => actor}

    assert Enum.map(decided, & &1["data"]) == [
             Map.merge(about, %{
               "interrupt" => %{"id" => "call_1"},
               "decision" => "approved",
               "assumed_by" => [%{"id" => "app:tok_1"}]
             }),
             Map.merge(about, %{"interrupt" => %{"id" => "call_2"}, "decision" => "rejected"})
           ]
  end

  test "a waiting call whose tool the agent no longer has is answered as an error once retries run out",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    test = self()

    answers(fake, [calling([call("call_1", "echo", %{"text" => "hi"})])])
    agent = start_agent(wardrik, "acme/triage")
    run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Echo hi"})
    until("wardrik.run.interrupted")

    :ok = WardrikCore.configure(agent, capabilities: [], retries: [attempts: 1, max_wait: 1])

    Wardrik.Testing.Model.answer(fake, [
      fn request ->
        send(test, {:sent, List.last(request["messages"])})
        answer("It's gone.")
      end
    ])

    run!(scope, "agent.approve", %{"agent" => "acme/triage", "interrupt" => "call_1"})
    until("wardrik.run.completed")

    assert_received {:sent, %{"role" => "tool", "tool_call_id" => "call_1", "content" => text}}
    assert text =~ "echo isn't offered now, so it didn't run."
  end

  describe "answering a call an agent waits on" do
    setup %{fake: fake, wardrik: wardrik, scope: scope} do
      answers(fake, [calling([call("call_1", "echo", %{"text" => "hi"})]), answer("Done.")])
      start_agent(wardrik, "acme/triage")
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Echo hi"})
      until("wardrik.run.interrupted")
      :ok
    end

    test "lists it, and approves it", %{scope: scope} do
      assert %{"status" => "parked", "interrupts" => [%{"id" => "call_1"}]} =
               run!(scope, "agent.read", %{"agent" => "acme/triage"})

      assert %{
               "interrupts" => [
                 %{
                   "agent" => %{"id" => "acme/triage"},
                   "interrupt" => %{"id" => "call_1"},
                   "run" => run,
                   "since" => since,
                   "asked" => asked
                 }
               ]
             } =
               run!(scope, "interrupts.list", %{})

      assert [%{"id" => ^run, "source" => ^asked}] =
               run!(scope, "agent.runs", %{"agent" => "acme/triage"})["runs"]

      assert {:ok, _since, 0} = DateTime.from_iso8601(since)

      assert %{"agents" => [%{"id" => "acme/triage", "status" => "parked"}]} =
               run!(scope, "agents.list", %{"agents" => ["acme/triage"]})

      assert %{"parked" => 1, "running" => 0} = run!(scope, "deployment.nodes", %{})

      assert %{"decisions" => [%{"id" => "call_1", "decision" => "approved"}]} =
               run!(scope, "agent.approve", %{
                 "agent" => "acme/triage",
                 "interrupt" => "call_1",
                 "note" => "Once."
               })

      assert %{"data" => %{"status" => "ok"}} = until("wardrik.tool_call.completed")
      until("wardrik.run.completed")
    end

    test "denies it, and tells the model why", %{scope: scope} do
      assert %{"decisions" => [%{"decision" => "rejected"}]} =
               run!(scope, "agent.deny", %{"agent" => "acme/triage", "interrupt" => "call_1"})

      assert %{"data" => %{"status" => "error"}} = until("wardrik.tool_call.completed")
    end

    test "refuses a call it doesn't wait on", %{scope: scope} do
      decisions = [%{"id" => "call_9", "decision" => "approve"}]

      assert assert_refused(scope, "agent.decide", %{
               "agent" => "acme/triage",
               "decisions" => decisions
             }) ==
               :conflict

      decisions = [%{"id" => "call_1", "decision" => "reject", "reason" => "No."}]
      run!(scope, "agent.decide", %{"agent" => "acme/triage", "decisions" => decisions})
      until("wardrik.run.completed")

      assert assert_refused(scope, "agent.decide", %{
               "agent" => "acme/triage",
               "decisions" => decisions
             }) ==
               :conflict
    end
  end

  test "says where a person signs in for a call", %{fake: fake, wardrik: wardrik, scope: scope} do
    answers(fake, [calling([call("call_1", "inbox", %{})])])
    agent = start_agent(wardrik, "acme/triage")
    run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Read my mail"})
    until("wardrik.run.interrupted")

    assert %{"url" => "https://example.com/sign-in"} =
             run!(scope, "agent.authorization", %{
               "agent" => "acme/triage",
               "interrupt" => "call_1"
             })

    assert assert_refused(scope, "agent.authorization", %{
             "agent" => "acme/triage",
             "interrupt" => "call_2"
           }) ==
             :not_found

    :ok = WardrikCore.interrupt(agent)
    until("wardrik.run.cancelled")

    assert assert_refused(scope, "agent.authorization", %{
             "agent" => "acme/triage",
             "interrupt" => "call_1"
           }) ==
             :not_found
  end

  describe "the agents a scope reaches" do
    setup %{fake: fake, wardrik: wardrik, scope: scope} do
      answers(fake, [answer("One."), answer("Two."), answer("Three.")])

      for id <- ["acme/triage", "acme/@jon/books", "globex/triage"] do
        start_agent(wardrik, id)
        run!(scope, "agent.ask", %{"agent" => id, "content" => "Hi"})
        until("wardrik.run.completed")
      end

      %{reader: build_limited_scope(wardrik, maria(), roles: [:reader], agents_of: ["acme"])}
    end

    test "lists only those", %{scope: scope, reader: reader} do
      assert %{"agents" => [%{"id" => "acme/triage", "status" => "idle"} = triage]} =
               run!(reader, "agents.list", %{})

      refute Map.has_key?(triage, "name")
      refute Map.has_key?(triage, "conversation")

      ids = for %{"id" => id} <- run!(scope, "agents.list", %{})["agents"], do: id
      assert ids == ["acme/@jon/books", "acme/triage", "globex/triage"]

      named = %{"agents" => ["acme/@jon/books", "acme/triage", "acme/nobody"]}
      ids = for %{"id" => id} <- run!(scope, "agents.list", named)["agents"], do: id
      assert ids == ["acme/@jon/books", "acme/triage"]

      named = %{"agents" => ["acme/@jon/books", "acme/triage"]}
      ids = for %{"id" => id} <- run!(reader, "agents.list", named)["agents"], do: id
      assert ids == ["acme/triage"]

      assert assert_refused(scope, "agents.list", %{"resources" => ["acme/*"]}) ==
               :invalid_request

      assert run!(scope, "agents.list", %{"agents" => ["acme/*"]}) == %{
               "agents" => [],
               "next" => nil
             }
    end

    test "reads only their events, and only their place in the cursor", %{
      scope: scope,
      reader: reader
    } do
      both = %{"agents" => ["acme/triage", "globex/triage"]}
      %{"events" => events, "next" => next} = run!(reader, "events.list", both)

      agents =
        events
        |> Enum.map(&Visible.agent_id/1)
        |> Enum.uniq()

      assert agents == ["acme/triage"]

      assert {:ok, %{{"acme/triage", nil} => _sequence} = cursor} = Cursor.decode(next)
      assert map_size(cursor) == 1

      %{"cursor" => head} = run!(reader, "events.head", both)
      assert {:ok, ^cursor} = Cursor.decode(head)

      %{"events" => completed} =
        run!(scope, "events.list", %{
          "agents" => ["acme/@jon/books", "acme/triage"],
          "types" => ["wardrik.run.completed"]
        })

      agents =
        completed
        |> Enum.map(&Visible.agent_id/1)
        |> Enum.sort()

      assert agents == ["acme/@jon/books", "acme/triage"]
    end

    test "follows only their events", %{fake: fake, scope: scope, reader: reader} do
      both = ["acme/triage", "globex/triage"]
      %{"cursor" => head} = run!(scope, "events.head", %{"agents" => both})

      {:ok, stream} =
        Wardrik.stream(reader, "events.list", %{
          "agents" => both,
          "after" => head,
          "types" => ["wardrik.message.created"]
        })

      answers(fake, [answer("Four."), answer("Five.")])
      run!(scope, "agent.ask", %{"agent" => "globex/triage", "content" => "Hi"})
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"})

      assert [{event, cursor}] = Enum.take(stream, 1)
      assert Visible.agent_id(event) == "acme/triage"
      assert {:ok, cursor} = Cursor.decode(cursor)
      assert Map.keys(cursor) == [{"acme/triage", nil}]
    end

    test "hides the others, and refuses what it may not do", %{reader: reader} do
      assert assert_refused(reader, "agent.read", %{"agent" => "globex/triage"}) == :not_found
      assert assert_refused(reader, "agent.read", %{"agent" => "acme/@jon/books"}) == :not_found

      assert assert_refused(reader, "agent.ask", %{"agent" => "acme/triage", "content" => "Hi"}) ==
               :forbidden

      assert assert_refused(reader, "audit.list", %{}) == :not_found
    end
  end

  describe "a conversation" do
    setup %{fake: fake, wardrik: wardrik, scope: scope} do
      echo = calling([call("call_1", "echo", %{"text" => "hi"})])
      answers(fake, [echo, echo, answer("Done.")])

      for id <- ["acme/triage", "globex/triage"] do
        start_agent(wardrik, id, conversation: "C1")
        run!(scope, "agent.ask", %{"agent" => id, "conversation" => "C1", "content" => "Echo"})
        until("wardrik.run.interrupted")
      end

      roles = [:reader, :messenger, :approver]
      %{reader: build_limited_scope(wardrik, maria(), roles: roles, agents_of: ["acme"])}
    end

    test "is reached only through its agent's authorization", %{reader: reader} do
      sample = %{
        "content" => "Hi",
        "interrupt" => "call_1",
        "decisions" => [%{"id" => "call_1", "decision" => "approve"}],
        "call" => "call_1",
        "node" => "nonode@nohost",
        "name" => "coding",
        "policy" => %{}
      }

      routed =
        for %{conversation: route} = operation <- WardrikProtocol.operations(),
            route,
            do: operation

      ids =
        routed
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids ==
               ~w(agent.approve agent.ask agent.authorization agent.calls agent.cancel agent.clear
                  agent.decide agent.deny agent.events agent.kill agent.move agent.policy_replay
                  agent.read agent.runs agent.stop agent.timeline)

      for operation <- routed do
        input = Map.take(sample, Map.keys(operation.input["properties"]))
        asked = if operation.id == "agent.ask", do: Map.delete(input, "call"), else: input
        hidden = Map.merge(asked, %{"agent" => "globex/triage", "conversation" => "C1"})
        assert assert_refused(reader, operation.id, hidden) == :not_found, operation.id
      end

      seen = %{"agent" => "acme/triage", "conversation" => "C1"}

      assert %{"conversation" => "C1", "interrupts" => [%{"id" => "call_1"}], "cursor" => cursor} =
               run!(reader, "agent.read", seen)

      assert {:ok, %{{"acme/triage", "C1"} => _sequence} = positions} = Cursor.decode(cursor)
      assert map_size(positions) == 1
      assert %{"events" => [_event | _events]} = run!(reader, "agent.events", seen)

      assert %{"decisions" => [%{"decision" => "approved"}]} =
               run!(reader, "agent.approve", Map.put(seen, "interrupt", "call_1"))
    end

    test "is listed, and its events and interrupts read, only through its agent's", %{
      scope: scope,
      reader: reader
    } do
      assert [%{"id" => "acme/triage", "conversations" => 1}] =
               run!(reader, "agents.list", %{})["agents"]

      assert run!(reader, "agents.list", %{"agents" => ["globex/triage"]})["agents"] == []

      assert [%{"agent" => "acme/triage", "id" => "C1"}] =
               run!(reader, "conversations.list", %{})["conversations"]

      assert run!(reader, "conversations.list", %{"agent" => "globex/triage"})["conversations"] ==
               []

      assert [%{"agent" => %{"id" => "acme/triage"}, "conversation" => "C1", "title" => "Echo"}] =
               run!(reader, "interrupts.list", %{})["interrupts"]

      both = %{"agents" => ["acme/triage", "globex/triage"]}
      %{"events" => events, "next" => next} = run!(reader, "events.list", both)
      assert events != []

      assert Enum.uniq(for event <- events, do: {event["agent"], event["conversation"]}) == [
               {"acme/triage", "C1"}
             ]

      assert run!(reader, "events.list", %{"agents" => ["globex/triage"]})["events"] == []

      %{"cursor" => everything} = run!(scope, "events.head", both)
      {:ok, all} = Cursor.decode(everything)
      assert Map.has_key?(all, {"globex/triage", "C1"})

      %{"cursor" => head} = run!(reader, "events.head", both)
      %{"next" => after_all} = run!(reader, "events.list", Map.put(both, "after", everything))

      for cursor <- [next, head, after_all] do
        assert {:ok, positions} = Cursor.decode(cursor)
        assert Map.keys(positions) == [{"acme/triage", "C1"}]
      end
    end

    test "asks the authorizer about its agent, and tells it the conversation", %{
      wardrik: wardrik
    } do
      test = self()

      decide = fn request ->
        send(test, {:authorize, request})
        :ok
      end

      scope = Wardrik.as(wardrik, maria(), context: %{decide: decide})
      seen = %{"agent" => "acme/triage", "conversation" => "C1"}

      for {operation, input} <- [
            {"agent.read", seen},
            {"agent.events", seen},
            {"agent.ask", Map.put(seen, "content", "Hi")},
            {"agent.approve", Map.put(seen, "interrupt", "call_1")}
          ] do
        run!(scope, operation, input)

        assert_received {:authorize,
                         %{resource: {:agent, "acme/triage"}, context: %{conversation: "C1"}}},
                        operation
      end
    end
  end

  describe "what the runner refuses" do
    test "input its schema doesn't take", %{scope: scope} do
      assert assert_refused(scope, "agent.ask", %{"agent" => "acme/triage"}) == :invalid_request

      for id <- ["", "acme\ntriage", String.duplicate("a", 256)] do
        assert assert_refused(scope, "agent.read", %{"agent" => id}) == :invalid_request

        assert assert_refused(scope, "agent.read", %{
                 "agent" => "acme/triage",
                 "conversation" => id
               }) ==
                 :invalid_request
      end

      assert assert_refused(scope, "events.list", %{"after" => "not a cursor"}) ==
               :invalid_request

      assert assert_refused(scope, "agent.events", %{"agent" => "acme/triage", "after" => "nope"}) ==
               :invalid_request
    end

    test "an agent that isn't running, an operation there isn't, and a stream there isn't", %{
      scope: scope
    } do
      for id <- ~w(agent.read agent.ask agent.cancel agent.authorization) do
        input = %{"agent" => "acme/nobody", "content" => "Hi", "interrupt" => "call_1"}
        input = Map.take(input, Map.keys(WardrikProtocol.operation(id).input["properties"]))
        assert assert_refused(scope, id, input) == :not_found
      end

      assert assert_refused(scope, "agent.unknown", %{}) == :not_found

      assert {:error, %Wardrik.Error{type: :not_supported}} =
               Wardrik.stream(scope, "agent.read", %{"agent" => "acme/triage"})

      assert {:error, %Wardrik.Error{type: :invalid_request}} =
               Wardrik.stream(scope, "events.list", %{"after" => "nope"})
    end
  end

  test "reads the audit", %{wardrik: wardrik, scope: scope} do
    change = {"agent.forgotten", "agents/acme%2Ftriage", %{"agent" => %{"id" => "acme/triage"}}}
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.record(event_log, change, actor: maria())

    assert %{"events" => [%{"type" => "wardrik.agent.forgotten"}], "next" => next} =
             run!(scope, "audit.list", %{"limit" => 10})

    assert %{"events" => []} = run!(scope, "audit.list", %{"starting_after" => next})
  end

  describe "a private conversation" do
    setup %{fake: fake, wardrik: wardrik, scope: scope} do
      echo = calling([call("call_1", "echo", %{"text" => "hi"})])
      answers(fake, [echo, echo, answer("Done.")])
      start_agent(wardrik, "acme/triage", conversation: "P1")

      run!(scope, "agent.ask", %{
        "agent" => "acme/triage",
        "conversation" => "P1",
        "content" => "Echo"
      })

      until("wardrik.run.interrupted")

      %{private: %{"agent" => "acme/triage", "conversation" => "P1"}, ana: ana(wardrik)}
    end

    defp ana(wardrik), do: Wardrik.as(wardrik, %Wardrik.Principal{id: "acme/@ana"})

    test "lets only its participants read, change or ask in it", %{
      scope: scope,
      ana: ana,
      private: private
    } do
      sample = %{
        "content" => "Hi",
        "interrupt" => "call_1",
        "name" => "coding",
        "policy" => %{}
      }

      content = ~w(agent.ask agent.authorization agent.calls agent.clear agent.events
                   agent.policy_replay agent.timeline)

      for %{conversation: route, id: id} = operation <- WardrikProtocol.operations(),
          route,
          id in content do
        input =
          sample
          |> Map.take(Map.keys(operation.input["properties"]))
          |> Map.merge(private)

        assert assert_refused(ana, id, input) == :forbidden, id
      end

      assert %{"events" => [_event | _events]} = run!(scope, "agent.events", private)
      assert %{"items" => [_item | _items]} = run!(scope, "agent.timeline", private)
    end

    test "shows others what surrounds it, and the calls they may decide", %{
      scope: scope,
      ana: ana,
      private: private
    } do
      assert %{"status" => "parked", "interrupts" => [], "activity" => activity} =
               run!(ana, "agent.read", private)

      refute Enum.any?(activity["doing"], &Map.has_key?(&1, "interrupts"))
      assert %{"interrupts" => [%{"id" => "call_1"}]} = run!(scope, "agent.read", private)
      assert %{"runs" => [_run]} = run!(ana, "agent.runs", private)

      assert [%{"id" => "P1", "participants" => ["acme/@maria"]} = listed] =
               run!(ana, "conversations.list", %{})["conversations"]

      refute Map.has_key?(listed, "title")

      assert [%{"title" => "Echo"}] = run!(scope, "conversations.list", %{})["conversations"]

      assert [%{"conversation" => "P1", "interrupt" => %{"id" => "call_1"}} = waiting] =
               run!(ana, "interrupts.list", %{})["interrupts"]

      refute Map.has_key?(waiting, "title")

      agents = %{"agents" => ["acme/triage"]}
      assert run!(ana, "events.list", agents)["events"] == []
      assert [_event | _events] = run!(scope, "events.list", agents)["events"]

      assert %{"decisions" => [%{"decision" => "approved"}]} =
               run!(ana, "agent.approve", Map.put(private, "interrupt", "call_1"))
    end

    test "keeps its calls from those who may not decide them", %{wardrik: wardrik} do
      reader =
        build_limited_scope(wardrik, %Wardrik.Principal{id: "acme/@ana"},
          roles: [:reader],
          agents_of: ["acme"]
        )

      assert run!(reader, "interrupts.list", %{})["interrupts"] == []
    end

    test "tells the authorizer its participants", %{wardrik: wardrik, private: private} do
      test = self()

      decide = fn request ->
        send(test, {:authorize, request})
        :ok
      end

      scope = Wardrik.as(wardrik, maria(), context: %{decide: decide})
      run!(scope, "agent.read", private)

      assert_received {:authorize,
                       %{context: %{conversation: "P1", participants: ["acme/@maria"]}}}
    end

    test "is started by a direct message on a channel, but not by one in a room", %{
      wardrik: wardrik,
      ana: ana
    } do
      slack = Wardrik.as(wardrik, maria(), actor: {:channel, "slack"})

      for {conversation, private?} <- [{"D1", true}, {"R1", false}] do
        start_agent(wardrik, "acme/triage", conversation: conversation)

        run!(slack, "agent.ask", %{
          "agent" => "acme/triage",
          "conversation" => conversation,
          "content" => "Hello",
          "private" => private?
        })
      end

      listed =
        ana
        |> run!("conversations.list", %{})
        |> Map.fetch!("conversations")
        |> Map.new(&{&1["id"], &1})

      assert %{"participants" => ["acme/@maria"]} = listed["D1"]
      refute Map.has_key?(listed["D1"], "title")
      assert %{"title" => "Hello"} = listed["R1"]
      refute Map.has_key?(listed["R1"], "participants")
    end

    test "is started for a person by a scope that acts for them", %{
      wardrik: wardrik,
      scope: scope,
      ana: ana,
      fake: fake
    } do
      answers(fake, [answer("Report.")])
      start_agent(wardrik, "acme/triage", conversation: "R1")

      reports =
        Wardrik.as(wardrik, %Wardrik.Principal{id: "acme/@ana"},
          context: %{acts_for: "acme/@maria"}
        )

      input = %{"agent" => "acme/triage", "conversation" => "R1"}
      run!(reports, "agent.ask", Map.put(input, "content", "Weekly report"))

      listed = run!(ana, "conversations.list", %{})["conversations"]

      assert %{"participants" => ["acme/@maria"]} =
               report = Enum.find(listed, &(&1["id"] == "R1"))

      refute Map.has_key?(report, "title")

      assert Enum.any?(
               run!(scope, "conversations.list", %{})["conversations"],
               &(&1["title"] == "Weekly report")
             )

      assert %{"items" => [_item | _items]} = run!(reports, "agent.timeline", input)
      assert assert_refused(ana, "agent.timeline", input) == :forbidden
    end

    test "is read by an agent working in another conversation private to the same person", %{
      wardrik: wardrik
    } do
      list = fn key ->
        context = Privacy.agent_context(wardrik, key)

        wardrik
        |> Wardrik.as(%Wardrik.Principal{id: "acme/@ana"},
          actor: {:agent, "acme/triage"},
          context: context
        )
        |> run!("conversations.list", %{})
        |> Map.fetch!("conversations")
      end

      assert [%{"title" => "Echo"}] = list.({"acme/triage", "P1"})
      assert [listed] = list.({"acme/triage", nil})
      refute Map.has_key?(listed, "title")
    end

    test "isn't read by its participant's own agent working in a shared conversation", %{
      wardrik: wardrik,
      private: private
    } do
      work_in = fn key ->
        context = Privacy.agent_context(wardrik, key)
        Wardrik.as(wardrik, maria(), actor: {:agent, "acme/triage"}, context: context)
      end

      alone = work_in.({"acme/triage", "P1"})
      assert [%{"title" => "Echo"}] = run!(alone, "conversations.list", %{})["conversations"]
      assert %{"items" => [_item | _items]} = run!(alone, "agent.timeline", private)

      shared = work_in.({"acme/triage", nil})
      assert [listed] = run!(shared, "conversations.list", %{})["conversations"]
      refute Map.has_key?(listed, "title")
      assert assert_refused(shared, "agent.timeline", private) == :forbidden
    end
  end
end
