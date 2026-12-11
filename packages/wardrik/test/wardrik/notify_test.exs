defmodule Wardrik.Test.Notified do
  @moduledoc "A notify target that sends the test each notice, and answers what the test set."
  @behaviour Wardrik.Notify

  @impl Wardrik.Notify
  def deliver(notice, opts) do
    send(opts[:test], {:notified, opts[:target], notice})
    answer(opts[:answers])
  end

  defp answer(nil), do: :ok
  defp answer(answers), do: Agent.get_and_update(answers, fn [next | rest] -> {next, rest} end)
end

defmodule Wardrik.Test.Board do
  @moduledoc "A channel that sends the test each notice posted in a room."
  @behaviour Wardrik.Channel

  @impl Wardrik.Channel
  def child_spec(_opts), do: %{id: __MODULE__, start: {Agent, :start_link, [fn -> nil end]}}

  @impl Wardrik.Channel
  def request(_request, _opts), do: %{status: 404, headers: %{}, body: ""}

  @impl Wardrik.Channel
  def notify(
        %Wardrik.Channel.Notification{workspace: workspace, room: room, notice: notice},
        opts
      ) do
    send(opts[:test], {:posted, opts[:channel], workspace, room, notice})
    :ok
  end
end

defmodule Wardrik.Test.Gives do
  @moduledoc "A resolver that gives every agent the notify targets it was given."
  @behaviour Wardrik.Resolver

  @impl Wardrik.Resolver
  def resolve(_request, notify), do: {:ok, %Wardrik.Resolved{notify: notify}}
end

defmodule Wardrik.NotifyTest do
  use ExUnit.Case, async: false
  use Mimic

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Notice
  alias Wardrik.Notify.Server

  @model "anthropic:claude-haiku-4-5"

  setup :set_mimic_global
  setup {Req.Test, :set_req_test_to_shared}

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    {:ok, answers} = Agent.start_link(fn -> Map.get(context, :answers, []) end)

    targets = [
      audit: {Wardrik.Test.Notified, test: self(), answers: context[:answers] && answers},
      hook:
        {Wardrik.Notify.Webhook,
         url: "https://hooks.example.com/wardrik",
         secret: {:secret, "HOOK_SECRET"},
         req_options: [plug: {Req.Test, __MODULE__}]},
      ops: {Wardrik.Notify.Room, channel: "board", room: "#ops"},
      lead: {Wardrik.Notify.Agent, agent: "acme/lead"},
      reports: {Wardrik.Notify.Agent, agent: "acme/lead", conversation: "reports"}
    ]

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Authorizer, test: self()},
        resolver:
          {Wardrik.Test.Owned,
           {:"wardrik #{context.test}", channels: Map.get(context, :channels, %{"board" => "W1"})}},
        name: :"wardrik #{context.test}",
        store: store,
        vault_keys: [Wardrik.Vault.generate_key()],
        capabilities: [tools: Wardrik.Test.Tools],
        channels: [board: {Wardrik.Test.Board, test: self()}],
        notify: [targets: targets, retries: [attempts: 2, max_wait: 0]],
        defaults: Map.get(context, :defaults, %{})
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    :ok =
      seal(wardrik, {"deployment", "HOOK_SECRET"}, "shh", :signing_secret)

    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{wardrik: wardrik, scope: owner(wardrik)}
  end

  defp define(scope, notify, fields \\ %{}, agent \\ "acme/triage") do
    definition =
      Map.merge(
        %{
          "model" => @model,
          "tools" => ["tools"],
          "policy" => %{"ask" => ["echo"]},
          "notify" => notify
        },
        fields
      )

    Wardrik.run(scope, "agent.define", Map.put(definition, "agent", agent))
  end

  defp model(answer), do: stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> answer end)

  # Asks as a trigger does, for no one: a turn someone asked for answers them, and notifies no one
  # else.
  defp trigger(scope, agent \\ "acme/triage") do
    wardrik = Wardrik.Instance.fetch!(scope.wardrik)
    {:ok, pid} = Wardrik.Operations.Running.ensure_awake(wardrik, agent)
    WardrikCore.ask(pid, "Go", %{trigger: "check"})
  end

  defp start_hook do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:hooked, conn.host, Map.new(conn.req_headers), body})
      Plug.Conn.send_resp(conn, 204, "")
    end)
  end

  defp giving(wardrik, notify), do: %{wardrik | resolver: {Wardrik.Test.Gives, notify}}

  defp fail(agent \\ "acme/triage"),
    do: %Notice{agent: agent, kind: :failed, at: DateTime.utc_now(), reason: "x"}

  describe "routes" do
    test "reads a name, a list, and to and on" do
      assert Wardrik.Notify.routes(%{"notify" => "ops"}) ==
               [%Wardrik.Notify.Route{to: ["ops"], on: [:parked, :failed]}]

      assert [%{to: ["ops", "slack:#x"]}] =
               Wardrik.Notify.routes(%{"notify" => ["ops", "slack:#x"]})

      assert Wardrik.Notify.routes(%{"notify" => %{"to" => "ops", "on" => ["finished"]}}) ==
               [%Wardrik.Notify.Route{to: ["ops"], on: [:finished]}]

      judged = %{"to" => "ops", "judge" => %{"question" => "Worth it?"}}

      assert [%{judge: %{question: "Worth it?", send: 0.5, model: "typesafe:jev-latest"}}] =
               Wardrik.Notify.routes(%{"notify" => judged})

      assert Wardrik.Notify.routes(%{}) == []
    end

    test "reads a list of routes, each with its own targets and events" do
      notify = [
        %{"to" => "ops", "on" => ["parked", "failed"]},
        %{"to" => ["lead"], "on" => ["finished"]}
      ]

      assert Wardrik.Notify.routes(%{"notify" => notify}) == [
               %Wardrik.Notify.Route{to: ["ops"], on: [:parked, :failed]},
               %Wardrik.Notify.Route{to: ["lead"], on: [:finished]}
             ]
    end

    test "refuses a definition that routes nowhere here", %{
      scope: scope
    } do
      assert {:error, %Wardrik.Error{type: :invalid_request, message: nowhere}} =
               define(scope, "pager")

      assert nowhere =~ "no notify target pager"

      assert {:error, %Wardrik.Error{message: teams}} = define(scope, "teams:#ops")
      assert teams =~ "teams:#ops"

      assert {:ok, _agent} = define(scope, ["audit", "board:#updates"])
    end
  end

  describe "judged notices" do
    @judged %{
      "to" => "audit",
      "on" => ["parked", "failed", "finished"],
      "judge" => %{"question" => "Would the owner want this now?", "send" => 0.7}
    }

    defp judging(answer) do
      test = self()

      stub(WardrikCore, :evaluate, fn context, args ->
        send(test, {:judged, context.step, args})
        answer
      end)
    end

    defp yes(probability),
      do: {:ok, %{"send" => %{"probability" => probability}}, %{input_tokens: 40, usd: 0.01}}

    test "holds an answer the judge doubts, and records it", %{scope: scope, wardrik: wardrik} do
      judging(yes(0.2))
      model({:ok, answer("Nothing new.")})
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)

      assert_receive {:judged, {:step, "notify"}, args}
      assert args[:model] == "typesafe:jev-latest"
      assert args[:questions]["send"].instructions == "Would the owner want this now?"
      assert args[:state] =~ "Nothing new."

      # The judge's step runs inside the notifier's cast, so the notifier is done once it answers.
      until("wardrik.step.completed")
      notifier = Server.name(wardrik.name)
      :sys.get_state(notifier)
      assert %{"events" => events} = run!(scope, "audit.list", %{})
      held = Enum.find(events, &(&1["type"] == "wardrik.notice.held"))

      assert %{"probability" => 0.2, "send" => 0.7, "agent" => %{"id" => "acme/triage"}} =
               held["data"]

      refute_received {:notified, _target, _notice}
      assert Wardrik.Spending.today(wardrik, "acme/triage")["usd"] >= 0.01
    end

    test "records each judge call in the agent's log, priced once", %{scope: scope} do
      expect(ReqLLM, :evaluate, fn _model, _state, _questions, _opts ->
        {:ok,
         %ReqLLM.Response{
           id: "eval",
           model: "jev",
           context: nil,
           message: nil,
           object: %{"send" => %{"probability" => 0.2}},
           usage: %{input_tokens: 40, output_tokens: 1, total_cost: 0.002}
         }}
      end)

      model({:ok, answer("Nothing new.")})
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)

      evaluated = until("wardrik.evaluation.completed")

      assert %{
               "model" => "typesafe:jev-latest",
               "status" => "ok",
               "answers" => %{"send" => %{"probability" => 0.2}},
               "questions" => %{"send" => "Would the owner want this now?"},
               "usage" => %{"input_tokens" => 40, "output_tokens" => 1},
               "cost" => %{"micro_usd" => 2000}
             } = evaluated["data"]

      notified = until("wardrik.step.completed")
      refute Map.has_key?(notified["data"], "cost")
    end

    test "sends an answer the judge favours", %{scope: scope} do
      judging(yes(0.9))
      model({:ok, answer("The site is down.")})
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :finished, text: "The site is down."}}
    end

    test "sends an answer the judge can't judge", %{scope: scope} do
      judging({:error, :down})
      model({:ok, answer("The site is down.")})
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :finished}}
    end

    test "notifies no one of an answer of NO_REPLY, and doesn't judge it", %{scope: scope} do
      judging(yes(0.9))
      model({:ok, answer("`NO_REPLY`\n")})
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)
      until("wardrik.run.completed")
      model({:ok, answer("The site is down.")})
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :finished, text: "The site is down."}}
      assert_received {:judged, {:step, "notify"}, _args}
      refute_received {:judged, _step, _args}
      refute_received {:notified, _target, %Notice{kind: :finished}}
    end

    test "notifies no one when a turn's last step answers NO_REPLY", %{scope: scope} do
      judging(yes(0.9))

      checking =
        ReqLLM.Context.assistant("Checking the inbox:", tool_calls: [call("c1", "inbox", %{})])

      expect(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        {:ok, %ReqLLM.Response{id: "resp", model: "test", context: nil, message: checking}}
      end)

      expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("NO_REPLY")} end)
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)
      until("wardrik.run.completed")
      model({:ok, answer("The site is down.")})
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :finished, text: "The site is down."}}
      refute_received {:notified, _target, %Notice{kind: :finished}}
    end

    test "never judges a failed turn", %{scope: scope} do
      judging(yes(0.0))
      model({:error, :boom})
      {:ok, _agent} = define(scope, @judged)
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :failed}}
      refute_received {:judged, _step, _args}
    end
  end

  describe "notices" do
    test "notifies of a turn that waits on a person, with each call's arguments", %{scope: scope} do
      model({:ok, calling([call("call_1", "echo", %{text: "hi"})])})
      {:ok, _agent} = define(scope, "audit")
      trigger(scope)

      assert_receive {:notified, "audit",
                      %Notice{kind: :parked, agent: "acme/triage", calls: [call]}}

      assert %{interrupt: %Wardrik.Interrupt{name: "echo"}, arguments: %{"text" => "hi"}} = call

      # Defining checks the agent may use the deployment's target, as the agent's principal.
      asked =
        for {:authorize, %{action: action} = request} <-
              elem(Process.info(self(), :messages), 1),
            not String.ends_with?(action, ".use"),
            do: request

      assert asked != []
      assert Enum.all?(asked, &(&1.principal.id == "acme/@maria"))
      refute Enum.any?(asked, &(&1.principal.id == "wardrik:notify"))
    end

    test "notifies of a turn that failed", %{scope: scope} do
      model({:error, :boom})
      {:ok, _agent} = define(scope, "audit")
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :failed, reason: reason}}
      assert is_binary(reason)
    end

    test "names the agent as its definition shows it, with no name where it has none", %{
      scope: scope
    } do
      model({:error, :boom})
      {:ok, _agent} = define(scope, "audit", %{"display_name" => "Triage"})
      trigger(scope)
      assert_receive {:notified, "audit", %Notice{agent: "acme/triage", name: "Triage"}}

      {:ok, _agent} = define(scope, "audit", %{}, "acme/other")
      trigger(scope, "acme/other")
      assert_receive {:notified, "audit", %Notice{agent: "acme/other", name: nil}}
    end

    @tag defaults: %{"display_name" => "Everyone"}
    test "names the agent as its defaults do, where its definition gives no name", %{
      scope: scope
    } do
      model({:error, :boom})
      {:ok, _agent} = define(scope, "audit")
      trigger(scope)
      assert_receive {:notified, "audit", %Notice{name: "Everyone"}}
    end

    test "sends each route's events to its own targets, notifying a target once", %{
      scope: scope,
      wardrik: wardrik
    } do
      model({:error, :boom})

      routes = [
        %{"to" => ["audit", "board:#ops"], "on" => ["finished"]},
        %{"to" => "audit", "on" => ["failed"]},
        %{"to" => "audit", "on" => ["failed"]}
      ]

      {:ok, _agent} = define(scope, routes)
      trigger(scope)
      assert_receive {:notified, "audit", %Notice{kind: :failed}}
      # The notifier notifies each target in the one cast, so it's done once it answers.
      notifier = Server.name(wardrik.name)
      :sys.get_state(notifier)
      refute_received {:notified, _target, _notice}
      refute_received {:posted, _channel, _workspace, _room, _notice}
    end

    test "notifies another agent, as a message from the agent, and never the agent itself", %{
      scope: scope,
      wardrik: wardrik
    } do
      model({:ok, answer("The site is down.")})
      {:ok, _lead} = define(scope, %{"to" => "lead", "on" => ["finished"]}, %{}, "acme/lead")
      {:ok, _triage} = define(scope, %{"to" => "lead", "on" => ["finished"]})
      trigger(scope)

      assert %{"parts" => [%{"content" => content}]} = receive_message("acme/lead")

      assert content ==
               "From agent acme/triage:\nIt finished a turn and answered:\nThe site is down."

      until("wardrik.run.completed")
      until("wardrik.run.completed")
      notifier = Server.name(wardrik.name)
      :sys.get_state(notifier)

      refute_received {Wardrik.EventLog, {"acme/lead", _conversation},
                       %{"type" => "wardrik.message.created"}}
    end

    test "notifies another agent in the conversation its target names", %{scope: scope} do
      model({:ok, answer("The site is down.")})
      {:ok, _lead} = define(scope, "audit", %{}, "acme/lead")
      {:ok, _triage} = define(scope, %{"to" => "reports", "on" => ["finished"]})
      trigger(scope)

      assert_receive {Wardrik.EventLog, {"acme/lead", "reports"},
                      %{"type" => "wardrik.message.created"}},
                     5_000

      refute_received {Wardrik.EventLog, {"acme/lead", nil},
                       %{"type" => "wardrik.message.created"}}
    end

    defp receive_message(agent) do
      receive do
        {Wardrik.EventLog, {^agent, _conversation},
         %{"type" => "wardrik.message.created"} = event} ->
          event["data"]["message"]
      after
        5_000 -> flunk("#{agent} was sent no message.")
      end
    end

    test "notifies of what a turn answered only where on asks for it", %{scope: scope} do
      model({:ok, answer("All quiet.")})
      {:ok, _agent} = define(scope, "audit")
      trigger(scope)
      until("wardrik.run.completed")
      refute_received {:notified, _target, _notice}

      {:ok, _agent} = define(scope, %{"to" => "audit", "on" => ["finished"]})
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :finished, text: "All quiet."}}
    end

    test "notifies no one that a turn someone asked for finished, since it answered them", %{
      scope: scope
    } do
      model({:ok, answer("Done.")})
      {:ok, _agent} = define(scope, %{"to" => "audit", "on" => ["failed", "finished"]})
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Go"})
      until("wardrik.run.completed")
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :finished, text: "Done."}}
      refute_received {:notified, _target, _notice}

      model({:error, :boom})
      run!(scope, "agent.ask", %{"agent" => "acme/triage", "content" => "Go"})

      assert_receive {:notified, "audit", %Notice{kind: :failed}}
    end

    @tag defaults: %{"notify" => "audit"}
    test "routes as the defaults say, where a definition says nothing", %{scope: scope} do
      model({:error, :boom})

      {:ok, _agent} =
        Wardrik.run(scope, "agent.define", %{"agent" => "acme/triage", "model" => @model})

      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :failed, agent: "acme/triage"}}
    end

    @tag answers: [{:error, :down}, :ok]
    test "tries a failed delivery again", %{scope: scope} do
      model({:error, :boom})
      {:ok, _agent} = define(scope, "audit")
      trigger(scope)

      assert_receive {:notified, "audit", %Notice{kind: :failed}}
      assert_receive {:notified, "audit", %Notice{kind: :failed}}
    end

    test "posts in a channel's room, in the workspace the agent's resolver gives", %{
      scope: scope
    } do
      model({:error, :boom})
      {:ok, _agent} = define(scope, ["board:#updates", "ops"])
      trigger(scope)

      assert_receive {:posted, "board", "W1", "#updates", %Notice{kind: :failed}}
      assert_receive {:posted, "board", "W1", "#ops", %Notice{kind: :failed}}
    end

    @tag channels: %{"board" => "W2"}
    test "posts only in the workspace the resolver gives, never another", %{wardrik: wardrik} do
      assert Wardrik.Notify.deliver(wardrik, "board:#updates", fail()) == :ok
      assert_receive {:posted, "board", "W2", "#updates", %Notice{}}
      refute_received {:posted, "board", "W1", _room, _notice}
    end

    @tag channels: %{}
    test "skips a channel's room when the agent's resolver gives it no workspace there", %{
      wardrik: wardrik
    } do
      assert {:skip, why} = Wardrik.Notify.deliver(wardrik, "board:#updates", fail())
      assert why =~ "no workspace in board"
      assert {:skip, _why} = Wardrik.Notify.deliver(wardrik, "ops", fail())
      refute_received {:posted, _channel, _workspace, _room, _notice}
    end

    test "posts signed JSON to a webhook", %{scope: scope} do
      test = self()

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:hooked, Map.new(conn.req_headers), body})
        Plug.Conn.send_resp(conn, 204, "")
      end)

      model({:error, :boom})
      {:ok, _agent} = define(scope, "hook")
      trigger(scope)

      assert_receive {:hooked, headers, body}
      assert headers["x-wardrik-event"] == "turn_failed"
      assert headers["x-wardrik-signature"] == Wardrik.Notify.Webhook.sign("shh", body)

      assert %{"event" => "turn_failed", "agent" => "acme/triage", "calls" => [], "text" => nil} =
               JSON.decode!(body)
    end

    test "sends a parked turn's calls to a webhook, and tries again an answer other than 2xx", %{
      scope: scope
    } do
      test = self()
      {:ok, statuses} = Agent.start_link(fn -> [500, 200] end)

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        status = Agent.get_and_update(statuses, fn [next | rest] -> {next, rest} end)
        send(test, {:hooked, status, JSON.decode!(body)})
        Plug.Conn.send_resp(conn, status, "")
      end)

      model({:ok, calling([call("call_1", "echo", %{text: "hi"})])})
      {:ok, _agent} = define(scope, "hook")
      trigger(scope)

      assert_receive {:hooked, 500, _body}
      assert_receive {:hooked, 200, %{"event" => "turn_parked", "calls" => [call]}}

      assert %{
               "name" => "echo",
               "arguments" => %{"text" => "hi"},
               "authorization" => false,
               "labels" => []
             } = call
    end
  end

  describe "options" do
    test "refuses an option it doesn't take" do
      assert_raise NimbleOptions.ValidationError, ~r/unknown options \[:target\]/, fn ->
        Wardrik.Notify.settings(target: [])
      end
    end

    test "checks each target's options as Wardrik starts, naming the target" do
      assert_raise ArgumentError,
                   ~r/notify target hook's options are invalid: unknown .*:uri/,
                   fn ->
                     Wardrik.Notify.settings(
                       targets: [hook: {Wardrik.Notify.Webhook, uri: "https://x.test"}]
                     )
                   end

      assert_raise ArgumentError,
                   ~r/notify target ops's options are invalid: required :room/,
                   fn ->
                     Wardrik.Notify.settings(
                       targets: [ops: {Wardrik.Notify.Room, channel: "board"}]
                     )
                   end

      assert_raise ArgumentError, ~r/target hook's/, fn ->
        Wardrik.Notify.settings(
          targets: [hook: {Wardrik.Notify.Webhook, url: "https://x.test", secret: {:vault, "X"}}]
        )
      end

      assert %{targets: %{"hook" => {Wardrik.Notify.Webhook, hook}, "ops" => {_room, ops}}} =
               Wardrik.Notify.settings(
                 targets: [
                   hook:
                     {Wardrik.Notify.Webhook,
                      url: "https://x.test", secret: {:secret, "HOOK_SECRET"}},
                   ops: {Wardrik.Notify.Room, channel: "board", room: "#ops"}
                 ]
               )

      assert hook[:secret] == {:secret, "HOOK_SECRET"} and hook[:req_options] == []
      assert ops == [channel: "board", room: "#ops"]
    end
  end

  describe "targets your app gives" do
    test "sends to the target the agent is resolved with, by its own options", %{
      wardrik: wardrik
    } do
      start_hook()

      wardrik =
        giving(wardrik, %{
          "mine" => {Wardrik.Test.Notified, test: self()},
          "hook" =>
            {Wardrik.Notify.Webhook,
             url: "https://hooks.acme.test/wardrik",
             secret: "acme-shh",
             req_options: [plug: {Req.Test, __MODULE__}]},
          "ops" => "ops"
        })

      assert :ok = Wardrik.Notify.deliver(wardrik, "mine", fail())
      assert_received {:notified, "mine", %Notice{agent: "acme/triage"}}

      assert :ok = Wardrik.Notify.deliver(wardrik, "hook", fail())
      assert_received {:hooked, "hooks.acme.test", headers, body}
      assert headers["x-wardrik-signature"] == Wardrik.Notify.Webhook.sign("acme-shh", body)

      assert {:skip, _why} = Wardrik.Notify.deliver(wardrik, "audit", fail())
      refute_received {:notified, "audit", _notice}

      route = %{"notify" => ["mine", "ops"]}
      {:ok, resolved} = Wardrik.Resolver.resolve_current(wardrik, "acme/triage")
      assert Wardrik.Notify.check(wardrik, resolved.notify, route) == :ok

      assert {:error, %Wardrik.Error{}} =
               Wardrik.Notify.check(wardrik, resolved.notify, %{"notify" => "audit"})
    end

    test "refuses a target that doesn't fit its schema, or names a secret it would read", %{
      wardrik: wardrik
    } do
      for {target, why} <- [
            {{Wardrik.Notify.Webhook, uri: "https://x.test"}, ~r/unknown options \[:uri\]/},
            {{Wardrik.Notify.Webhook, url: "https://x.test", secret: {:secret, "HOOK_SECRET"}},
             ~r/its secret names a secret, which isn't read/},
            {{String, []}, ~r/String isn't a notify target/},
            {:hook, ~r/isn't a target's name or \{module, opts\}/}
          ] do
        given = giving(wardrik, %{"hook" => target})

        assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
                 Wardrik.Resolver.resolve_current(given, "acme/triage")

        assert message =~ why
      end
    end
  end
end
