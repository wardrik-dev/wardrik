defmodule WardrikCore.AgentTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikCore.Test.LLM

  alias Wardrik.Credentials.Authorization
  alias Wardrik.Principal
  alias WardrikCore.Test.Echo
  alias WardrikCore.Test.ParkTools

  @heartbeats :"durable_server_heartbeats_Elixir.WardrikCore.Agents"

  @moduletag :capture_log

  defmodule Trace do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Wardrik.Context{step: :turn} = context, next, _opts) do
      trace = Map.get_lazy(context.metadata, :trace, fn -> System.unique_integer() end)
      send(WardrikCore.AgentTest, {:trace, trace})
      context = put_in(context.metadata[:trace], trace)
      next.(context)
    end

    def call(context, next, _opts), do: next.(context)
  end

  defmodule Counter do
    @behaviour Wardrik.Middleware
    @behaviour Wardrik.Format

    alias Wardrik.Context

    @impl Wardrik.Middleware
    def formats, do: [__MODULE__]

    @impl Wardrik.Format
    def type, do: "test_counter"

    @impl Wardrik.Format
    def version, do: 1

    @impl Wardrik.Format
    def dump(count), do: count

    @impl Wardrik.Format
    def load(1, count), do: {:ok, count}

    @impl Wardrik.Middleware
    def call(%Context{step: :turn} = context, next, _opts) do
      context = Context.update_private(context, __MODULE__, 1, &(&1 + 1))
      send(WardrikCore.AgentTest, {:turns, Context.get_private(context, __MODULE__)})
      next.(context)
    end

    def call(context, next, _opts), do: next.(context)
  end

  defmodule Settings do
    @behaviour WardrikCore.Configure

    @impl true
    def configure(_key, settings), do: {:ok, settings}
  end

  defmodule Late do
    @behaviour WardrikCore.Configure

    @impl true
    def configure(_key, {counter, settings}) do
      case :counters.get(counter, 1) do
        0 ->
          :counters.add(counter, 1, 1)
          :none

        _asked ->
          {:ok, settings}
      end
    end
  end

  defmodule Blocking do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "block",
          description: "Blocks until released",
          run: fn _args, %{step: {:tool_call, call}} ->
            send(WardrikCore.AgentTest, {:tool_running, call.id, self()})
            receive do: (:release -> {:ok, "released"})
          end,
          annotations: [idempotent: true]
        )
      ]
    end
  end

  defmodule Refund do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "refund",
          description: "Refunds a customer",
          run: fn _args, %{step: {:tool_call, call}} ->
            send(WardrikCore.AgentTest, {:refunded, call.id})
            {:ok, "refunded"}
          end
        )
      ]
    end
  end

  defmodule Pay do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "pay",
          description: "Pays until released",
          run: fn _args, %{step: {:tool_call, call}} ->
            send(WardrikCore.AgentTest, {:tool_running, call.id, self()})
            receive do: (:release -> {:ok, "paid"})
          end
        )
      ]
    end
  end

  defmodule PayOnceSignedIn do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "pay",
          description: "Waits on a sign-in, then pays until released",
          run: &pay/2
        )
      ]
    end

    defp pay(_args, %{resume: nil}),
      do: {:park, Authorization.new("bank", "https://sign.in")}

    defp pay(_args, %{step: {:tool_call, call}}) do
      send(WardrikCore.AgentTest, {:tool_running, call.id, self()})
      receive do: (:release -> {:ok, "paid"})
    end
  end

  defmodule SignIn do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "calendar",
          description: "Waits on a sign-in",
          run: fn _args, _context ->
            {:park, Authorization.new("calendar", "https://sign.in")}
          end
        )
      ]
    end
  end

  setup :set_mimic_global

  setup do
    handler = "agent-test-#{System.unique_integer([:positive])}"

    events = [
      [:wardrik_core, :agent, :start],
      [:wardrik_core, :agent, :stop],
      [:wardrik_core, :message, :queued],
      [:wardrik_core, :turn, :start],
      [:wardrik_core, :turn, :stop],
      [:wardrik_core, :turn, :checkpoint],
      [:wardrik_core, :tool_call, :replayed],
      [:wardrik_core, :step, :stop]
    ]

    :telemetry.attach_many(handler, events, &__MODULE__.handle_event/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)
    :ok
  end

  def handle_event([:wardrik_core | event], _measurements, metadata, test),
    do: send(test, {event, metadata})

  test "a turn that crashes leaves the agent running and its message in history" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> raise "boom" end)
    {id, agent} = start_agent()

    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :crash}}

    assert %{state: :idle, in_flight: [], messages: [%{role: :user}]} = agent_state(agent)
  end

  test "compacts its memory as soon as a turn ends with nothing else to run" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)
    {id, agent} = start_agent()
    _state = agent_state(agent)
    :erlang.trace(agent, true, [:running])

    WardrikCore.ask(agent, "hi")

    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    assert_receive {:trace, ^agent, :out, {_module, hibernate, _arity}}
                   when hibernate in [:hibernate, :loop_hibernate]
  end

  test "a turn that fails leaves its message in history" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:error, :rate_limited} end)
    {id, agent} = start_agent()

    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :error, reason: _reason}}

    assert %{state: :idle, in_flight: [], messages: [%{role: :user}]} = agent_state(agent)
  end

  test "a message survives the agent dying mid-turn, and runs when it comes back" do
    test = self()

    ReqLLM
    |> expect(:stream_text, fn _, _, _ ->
      send(test, :generating)
      receive do: (:never -> :ok)
    end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent()
    WardrikCore.ask(agent, "hi")
    assert_receive :generating

    ref = Process.monitor(agent)
    Process.exit(agent, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, :killed}

    {^id, agent} = start_agent(agent_id: id)

    assert_receive {[:turn, :stop],
                    %{agent_id: ^id, outcome: :ok, messages: [%{role: :assistant}]}}

    assert %{messages: messages} = agent_state(agent)
    assert [:user, :assistant] = Enum.map(messages, & &1.role)
  end

  test "an agent stopped before its run calls a tool finishes that run when it starts again" do
    test = self()

    ReqLLM
    |> expect(:stream_text, fn _, _, _ ->
      send(test, :generating)
      receive do: (:never -> :ok)
    end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert [:user] = Enum.map(messages, & &1.role)
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent()
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :run, span: span}}
    assert_receive :generating

    assert :ok = WardrikCore.stop(agent)
    assert_receive {[:agent, :stop], %{agent_id: ^id}}
    refute_received {[:turn, :stop], %{agent_id: ^id}}

    {^id, agent} = start_agent(agent_id: id)
    assert_receive {[:agent, :start], %{agent_id: ^id, state: :due}}
    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :recover, span: ^span}}
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok, span: ^span}}
    refute_received {[:turn, :start], %{agent_id: ^id, kind: :run}}

    assert %{state: :idle, checkpoint: nil, messages: messages} = agent_state(agent)
    assert [:user, :assistant] = Enum.map(messages, & &1.role)
  end

  test "an agent killed while its tools run comes back by itself and finishes its turn" do
    Process.register(self(), WardrikCore.AgentTest)
    backend = {WardrikCore.Backends.MemoryStore, name: :crash_test}
    start_supervised!({WardrikCore.Backends.MemoryStore, name: :crash_test})

    start_supervised!(
      {WardrikCore,
       name: CrashTest,
       prefix: "crash/",
       backend: backend,
       configure: {Settings, [model: "anthropic:claude-haiku-4-5", capabilities: [Blocking]]},
       discovery_interval_ms: 50,
       initial_discovery_delay_ms: 0}
    )

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("call-a", "block")])} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    id = "agent-#{System.unique_integer([:positive])}"

    {:ok, agent} =
      WardrikCore.start_agent(CrashTest,
        agent_id: id,
        model: "anthropic:claude-haiku-4-5",
        capabilities: [Blocking]
      )

    WardrikCore.ask(agent, "hi")
    assert_receive {:tool_running, "call-a", _tool}
    assert_receive {[:turn, :checkpoint], %{agent_id: ^id}}
    Process.exit(agent, :kill)

    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :recover}}, 5_000
    assert_receive {:tool_running, "call-a", tool}
    send(tool, :release)
    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :recover, outcome: :ok}}
  end

  test "an agent restored after a crash sends the model the same request it would have" do
    Process.register(self(), WardrikCore.AgentTest)
    test = self()
    backend = {WardrikCore.Backends.MemoryStore, name: :same_request}
    start_supervised!({WardrikCore.Backends.MemoryStore, name: :same_request})

    settings = [
      model: "anthropic:claude-haiku-4-5",
      instructions: "Be brief.",
      capabilities: [Echo]
    ]

    start_supervised!(
      {WardrikCore,
       name: SameRequest,
       prefix: "same/",
       backend: backend,
       configure: {Settings, settings},
       discovery_interval_ms: 50,
       initial_discovery_delay_ms: 0}
    )

    stub(ReqLLM, :stream_text, fn model, messages, opts ->
      send(test, {:request, model, messages, opts[:tools]})
      {:ok, answer("Hi.")}
    end)

    id = "agent-#{System.unique_integer([:positive])}"
    {:ok, agent} = WardrikCore.start_agent(SameRequest, [agent_id: id] ++ settings)
    assert_receive {[:agent, :start], %{agent_id: ^id}}

    WardrikCore.ask(agent, "hi", %{id: "msg_1", sent_at: ~U[2026-11-13 12:00:00Z]})
    assert_receive {:request, model, first, tools}
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    Process.exit(agent, :kill)

    assert_receive {[:agent, :start], %{agent_id: ^id}}, 5_000
    restored = WardrikCore.whereis(SameRequest, id)

    assert {:error, :already_asked} = WardrikCore.ask(restored, "hi", %{id: "msg_1"})

    WardrikCore.ask(restored, "again", %{id: "msg_2", sent_at: ~U[2026-11-13 12:01:00Z]})
    assert_receive {:request, ^model, second, tools_again}

    assert Enum.take(second, length(first)) == first

    assert Enum.map(tools_again, &ReqLLM.Tool.to_schema/1) ==
             Enum.map(tools, &ReqLLM.Tool.to_schema/1)
  end

  test "a loaded agent asks for its settings again when it got none the first time" do
    backend = {WardrikCore.Backends.MemoryStore, name: :late_settings}
    start_supervised!({WardrikCore.Backends.MemoryStore, name: :late_settings})
    counter = :counters.new(1, [])
    settings = [model: "anthropic:claude-haiku-4-5", capabilities: [Echo]]

    start_supervised!(
      {WardrikCore,
       name: LateSettings,
       prefix: "late/",
       backend: backend,
       configure: {Late, {counter, settings}},
       discovery_interval_ms: 50,
       initial_discovery_delay_ms: 0}
    )

    id = "agent-#{System.unique_integer([:positive])}"
    {:ok, agent} = WardrikCore.start_agent(LateSettings, [agent_id: id] ++ settings)
    assert_receive {[:agent, :start], %{agent_id: ^id}}
    Process.exit(agent, :kill)

    assert_receive {[:agent, :start], %{agent_id: ^id}}, 5_000
    assert :counters.get(counter, 1) == 1
  end

  test "an agent lost while its tools run recovers the batch without asking the model again" do
    Process.register(self(), WardrikCore.AgentTest)

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("call-a", "block")])} end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert %{role: :tool, tool_call_id: "call-a"} = List.last(messages)
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent(capabilities: [Blocking])
    WardrikCore.ask(agent, "hi")
    assert_receive {:tool_running, "call-a", _tool}
    assert_receive {[:turn, :checkpoint], %{agent_id: ^id}}

    ref = Process.monitor(agent)
    Process.exit(agent, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, :killed}

    {^id, agent} = start_agent(agent_id: id, capabilities: [Blocking])
    assert_receive {[:agent, :start], %{agent_id: ^id, state: :due}}
    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :recover}}
    assert_receive {:tool_running, "call-a", tool}
    send(tool, :release)
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    assert %{state: :idle, checkpoint: nil, in_flight: [], messages: messages} =
             agent_state(agent)

    assert [:user, :assistant, :tool, :assistant] = Enum.map(messages, & &1.role)
  end

  test "an agent lost after a call finished uses the call's result and doesn't run it again" do
    Process.register(self(), WardrikCore.AgentTest)
    test = self()

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("call-a", "refund")])} end)
    |> expect(:stream_text, fn _, _, _ ->
      send(test, :thinking)
      receive do: (:never -> :ok)
    end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert %{role: :tool, tool_call_id: "call-a"} = List.last(messages)
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent(capabilities: [Refund])
    WardrikCore.ask(agent, "hi")
    assert_receive {:refunded, "call-a"}
    assert_receive :thinking

    ref = Process.monitor(agent)
    Process.exit(agent, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, :killed}

    {^id, _agent} = start_agent(agent_id: id, capabilities: [Refund])
    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :recover}}

    assert_receive {[:tool_call, :replayed],
                    %{agent_id: ^id, call: %{id: "call-a"}, response: {:ok, "refunded"}}}

    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    refute_received {:refunded, "call-a"}
  end

  test "gives each message an id, keeping one it was given" do
    stub(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent()
    WardrikCore.ask(agent, "hi")

    assert_receive {[:message, :queued],
                    %{agent_id: ^id, message: %{metadata: %{id: "msg_" <> _random}}}}

    WardrikCore.ask(agent, "again", %{id: "mine"})
    assert_receive {[:message, :queued], %{agent_id: ^id, message: %{metadata: %{id: "mine"}}}}
  end

  test "tells the model when each message was sent, keeping the message as it was asked" do
    test = self()

    stub(ReqLLM, :stream_text, fn _, messages, _ ->
      send(test, {:prompted, messages})
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent()
    WardrikCore.ask(agent, "Post it on Tuesday.", %{sent_at: ~U[2026-11-12 23:40:00Z]})
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    assert_receive {:prompted, [%{content: [%{text: "Post it on Tuesday."}, %{text: sent}]}]}
    assert sent == "(Sent Thursday 2026-11-12 23:40 UTC.)"

    assert [%{content: [%{text: "Post it on Tuesday."}]} | _] = WardrikCore.history(agent)
  end

  test "tells the model what the app knows, after the message and apart from it" do
    test = self()

    stub(ReqLLM, :stream_text, fn _, messages, _ ->
      send(test, {:prompted, messages})
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent()
    context = "The person is on the MCP servers page."
    WardrikCore.ask(agent, "Add Linear.", %{context: context, sent_at: ~U[2026-11-12 23:40:00Z]})
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    assert_receive {:prompted,
                    [%{content: [%{text: "Add Linear."}, %{text: app}, %{text: sent}]}]}

    assert app == "(From the app the person writes in, not from the person: #{context})"
    assert sent =~ "(Sent "

    assert [%{content: [%{text: "Add Linear."}], metadata: %{context: ^context}} | _] =
             WardrikCore.history(agent)
  end

  describe "instructions" do
    test "are the system prompt of every model call, and never part of the conversation" do
      ReqLLM
      |> expect(:stream_text, fn _, [system, %{role: :user}], _ ->
        assert %{role: :system, content: [%{text: "Be brief."}]} = system
        {:ok, answer("Hi.")}
      end)
      |> expect(:stream_text, fn _, [system | _messages], _ ->
        assert %{role: :system, content: [%{text: "Be kind."}]} = system
        {:ok, answer("Hello.")}
      end)

      {id, agent} = start_agent(instructions: "Be brief.")
      WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

      history = WardrikCore.history(agent)
      assert [:user, :assistant] = Enum.map(history, & &1.role)

      :ok = WardrikCore.configure(agent, instructions: "Be kind.")
      WardrikCore.ask(agent, "hello")
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    end
  end

  describe "kill/2" do
    test "stops one running call, and the turn goes on without it" do
      Process.register(self(), WardrikCore.AgentTest)

      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("call-a", "block")])} end)
      |> expect(:stream_text, fn _, messages, _ ->
        assert %{role: :tool} = tool_result = List.last(messages)
        assert [%{text: text}] = tool_result.content
        assert text =~ "The call was stopped before it finished."
        {:ok, answer("done")}
      end)

      {id, agent} = start_agent(capabilities: [Blocking])
      WardrikCore.ask(agent, "first")
      assert_receive {:tool_running, "call-a", tool}
      tool_ref = Process.monitor(tool)

      assert :ok = WardrikCore.kill(agent, "call-a")
      assert_receive {:DOWN, ^tool_ref, :process, _pid, :killed}
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

      assert {:error, :not_running} = WardrikCore.kill(agent, "call-a")
    end

    test "has nothing to stop on a call it isn't running" do
      {_id, agent} = start_agent()

      assert {:error, :not_running} = WardrikCore.kill(agent, "call-9")
    end
  end

  describe "nodes/1, placements/1, running/1 and move/3" do
    test "leave out a node that left the cluster" do
      here = to_string(node())
      :ets.insert(@heartbeats, {"wardrik@10.0.0.9", nil, 0, %{}, %{}, %{}, nil})
      on_exit(fn -> :ets.delete(@heartbeats, "wardrik@10.0.0.9") end)

      nodes = WardrikCore.nodes()

      assert here in nodes
      refute "wardrik@10.0.0.9" in nodes
    end

    test "say where each agent runs, and start one again where it's told" do
      here = to_string(node())
      {id, agent} = start_agent()

      assert here in WardrikCore.nodes()
      assert %{{^id, nil} => ^here} = WardrikCore.placements()
      assert %{{^id, nil} => ^agent} = WardrikCore.running()

      assert {:ok, moved} = WardrikCore.move(id, to: here)
      refute moved == agent
      assert %{agent_id: ^id, state: :idle} = agent_state(moved)

      assert {:error, :no_such_node} = WardrikCore.move(id, to: "nowhere@nohost")
      assert {:error, :not_found} = WardrikCore.move("agent-never", to: here)

      :ok = WardrikCore.stop(moved)
      assert %{{^id, nil} => nil} = WardrikCore.placements()
      refute Map.has_key?(WardrikCore.running(), {id, nil})
    end
  end

  describe "delete/2" do
    test "stops an agent and forgets it" do
      {id, agent} = start_agent()
      ref = Process.monitor(agent)

      assert :ok = WardrikCore.delete(id)
      assert_receive {:DOWN, ^ref, :process, _pid, _reason}

      refute {id, nil} in WardrikCore.list()
      assert :ok = WardrikCore.delete(id)
    end
  end

  describe "interrupt/1" do
    test "stops a running turn and its tools, then runs what was queued behind it" do
      Process.register(self(), WardrikCore.AgentTest)

      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("call-a", "block")])} end)
      |> expect(:stream_text, fn _, messages, _ ->
        assert [:user, :user] = Enum.map(messages, & &1.role)
        {:ok, answer("done")}
      end)

      {id, agent} = start_agent(capabilities: [Blocking])
      WardrikCore.ask(agent, "first")
      assert_receive {:tool_running, "call-a", tool}
      WardrikCore.ask(agent, "second")
      tool_ref = Process.monitor(tool)

      assert :ok = WardrikCore.interrupt(agent)
      assert_receive {:DOWN, ^tool_ref, :process, _pid, _reason}

      assert_receive {[:turn, :stop],
                      %{agent_id: ^id, outcome: :interrupted, kept: 1, dropped: 0}}

      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

      assert %{state: :idle, checkpoint: nil, messages: messages} = agent_state(agent)
      assert [:user, :user, :assistant] = Enum.map(messages, & &1.role)
    end

    test "drops a parked turn without its unanswered tool request" do
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)

      {id, agent} = start_agent(middleware: [ParkTools])
      WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

      assert :ok = WardrikCore.interrupt(agent)

      assert_receive {[:turn, :stop],
                      %{agent_id: ^id, outcome: :interrupted, kept: 1, dropped: 0}}

      assert %{state: :idle, parked: nil, messages: [%{role: :user}]} = agent_state(agent)
      assert {:error, :not_parked} = WardrikCore.resume(agent, %{"1" => :approve})
    end

    test "has nothing to stop on an idle agent" do
      {_id, agent} = start_agent()

      assert {:error, :idle} = WardrikCore.interrupt(agent)
    end
  end

  test "a turn past its timeout is stopped" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> receive do: (:never -> :ok) end)

    {id, agent} = start_agent(timeout: 50)
    WardrikCore.ask(agent, "hi")

    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :timeout}}
    assert %{state: :idle, messages: [%{role: :user}]} = agent_state(agent)
  end

  test "a message sent during a turn steers it: the turn yields, and the next one answers it" do
    Process.register(self(), WardrikCore.AgentTest)

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("call-a", "block")])} end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert [:user, :assistant, :tool, :user] = Enum.map(messages, & &1.role)
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent(capabilities: [Blocking])
    :ok = WardrikCore.ask(agent, "first")
    assert_receive {:tool_running, "call-a", tool}

    :ok = WardrikCore.ask(agent, "actually, second")
    send(tool, :release)

    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    history = WardrikCore.history(agent)
    assert [:user, :assistant, :tool, :user, :assistant] = Enum.map(history, & &1.role)
  end

  test "status, history and stop" do
    test = self()

    ReqLLM
    |> expect(:stream_text, fn _, _, _ ->
      send(test, :generating)
      receive do: (:never -> :ok)
    end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent()
    assert :idle = WardrikCore.status(agent)
    assert [] = WardrikCore.history(agent)

    :ok = WardrikCore.ask(agent, "hi")
    assert_receive :generating
    assert :running = WardrikCore.status(agent)

    ref = Process.monitor(agent)
    assert :ok = WardrikCore.stop(agent)
    assert_receive {:DOWN, ^ref, :process, _pid, _reason}
    assert_receive {[:agent, :stop], %{agent_id: ^id}}

    {^id, agent} = start_agent(agent_id: id)

    assert_receive {[:turn, :stop],
                    %{agent_id: ^id, outcome: :ok, messages: [%{role: :assistant}]}}

    history = WardrikCore.history(agent)
    assert [:user, :assistant] = Enum.map(history, & &1.role)
  end

  test "an ask, a park and a resume emit their lifecycle in order" do
    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent(middleware: [ParkTools])
    assert_receive {[:agent, :start], %{agent_id: ^id, state: :idle}}

    :ok = WardrikCore.ask(agent, "hi")

    assert_receive {[:message, :queued],
                    %{agent_id: ^id, message: %{metadata: %{id: message_id}}}}

    assert_receive {[:turn, :start],
                    %{agent_id: ^id, kind: :run, span: span, message_ids: [^message_id]}}

    assert_receive {[:turn, :stop],
                    %{agent_id: ^id, kind: :run, outcome: :park, reason: {:tool_calls, [_]}}}

    :ok = WardrikCore.resume(agent, %{"1" => :approve}, %{by: "maria"})

    assert_receive {[:turn, :start],
                    %{agent_id: ^id, kind: :resume, metadata: %{by: "maria"}, span: ^span}}

    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :ok}}
  end

  test "a run says which triggers sent the messages it answers" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent()
    assert_receive {[:agent, :start], %{agent_id: ^id, state: :idle}}

    :ok = WardrikCore.ask(agent, "Check the inbox.", %{trigger: "daily"})

    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :run, triggers: ["daily"]}}
    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :run, outcome: :ok}}
  end

  defmodule Drowsy do
    @behaviour WardrikCore.Sleep

    @impl WardrikCore.Sleep
    def prepare(key, test) do
      send(test, {:preparing, key, self()})

      receive do
        :slept -> :ok
      end
    end
  end

  describe "going to sleep" do
    test "stops after idle_timeout, once its sleep has run, and keeps its conversation" do
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

      {id, agent} = start_agent(idle_timeout: 50, sleep: {Drowsy, self()})
      ref = Process.monitor(agent)
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

      assert_receive {:preparing, {^id, nil}, preparing}, 1000
      assert %{state: :idle} = agent_state(agent)
      refute_received {:DOWN, ^ref, _, _, _}

      send(preparing, :slept)
      assert_receive {:DOWN, ^ref, :process, ^agent, _reason}, 1000
      assert {id, nil} in WardrikCore.list()
    end

    test "answers a message that comes while its sleep runs, and waits again" do
      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, answer("first")} end)
      |> expect(:stream_text, fn _, _, _ -> {:ok, answer("second")} end)

      {id, agent} = start_agent(idle_timeout: 50, sleep: {Drowsy, self()})
      ref = Process.monitor(agent)
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {:preparing, {^id, nil}, preparing}, 1000

      :ok = WardrikCore.ask(agent, "one more")
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
      send(preparing, :slept)

      refute_receive {:DOWN, ^ref, _, _, _}, 30
      assert_receive {:preparing, {^id, nil}, again}, 1000
      send(again, :slept)
      assert_receive {:DOWN, ^ref, :process, ^agent, _reason}, 1000
    end

    test "stays awake by default" do
      {_id, agent} = start_agent()
      assert %{idle_timer: nil} = agent_state(agent)
    end
  end

  describe "waiting on a person" do
    test "rejects what nobody answered within approval_timeout, and goes on" do
      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)
      |> expect(:stream_text, fn _, messages, _ ->
        assert %{role: :tool, content: [%{text: text}]} = List.last(messages)
        assert text =~ "Nobody answered within 1 second, so it wasn't done."
        {:ok, answer("done")}
      end)

      {id, agent} = start_agent(middleware: [ParkTools], approval_timeout: 1000)
      assert WardrikCore.expires_at(agent) == nil
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :run, outcome: :park}}
      assert %{state: :waiting, parked: %{at: at}} = agent_state(agent)
      assert WardrikCore.expires_at(agent) == DateTime.add(at, 1000, :millisecond)

      assert_receive {[:turn, :start],
                      %{agent_id: ^id, kind: :resume, metadata: %{expired: true}}},
                     2000

      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :ok}}
    end

    test "rejects a call waiting on a sign-in, rather than waiting again" do
      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "calendar")])} end)
      |> expect(:stream_text, fn _, messages, _ ->
        assert %{role: :tool, content: [%{text: text}]} = List.last(messages)
        assert text =~ "Nobody answered within 1 second"
        {:ok, answer("done")}
      end)

      {id, agent} = start_agent(capabilities: [SignIn], approval_timeout: 1000)
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :run, outcome: :park}}
      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :ok}}
    end

    test "waits on a person for as long as it takes by default" do
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)

      {id, agent} = start_agent(middleware: [ParkTools])
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :run, outcome: :park}}

      assert WardrikCore.expires_at(agent) == nil
      assert %{state: :waiting, expiry: nil} = agent_state(agent)
    end

    test "times the wait on a person again when the clock jumps, as after the machine slept" do
      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)
      |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

      {id, agent} = start_agent(middleware: [ParkTools], approval_timeout: :timer.hours(1))
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :run, outcome: :park}}

      %{expiry: timer} = agent_state(agent)
      assert :erlang.read_timer(timer) > :timer.minutes(59)

      clock_jumps(agent)
      %{expiry: again} = agent_state(agent)
      assert again != timer
      assert :erlang.read_timer(timer) == false
      refute_receive {[:turn, :start], %{agent_id: ^id, kind: :resume}}, 100

      :sys.replace_state(agent, fn server ->
        update_in(server.user_state.parked.at, &DateTime.add(&1, -2, :hour))
      end)

      clock_jumps(agent)

      assert_receive {[:turn, :start],
                      %{agent_id: ^id, kind: :resume, metadata: %{expired: true}}}

      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :ok}}
    end

    test "keeps when a turn parked, and counts a turn kept before that from as it loads" do
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)

      {id, agent} = start_agent(middleware: [ParkTools])
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :run, outcome: :park}}

      state = agent_state(agent)
      dumped = WardrikCore.Agent.dump_state(state)
      assert %{"parked" => %{"at" => at}} = dumped
      assert at == DateTime.to_iso8601(state.parked.at)

      before = DateTime.utc_now()
      old = %{dumped | "parked" => Map.delete(dumped["parked"], "at")}

      assert %{deferred: %{"parked" => %{"at" => upgraded}}} =
               WardrikCore.Agent.load_state(1, old)

      {:ok, upgraded, _offset} = DateTime.from_iso8601(upgraded)
      refute DateTime.before?(upgraded, DateTime.truncate(before, :second))
    end
  end

  test "a turn keeps its metadata across a park and resume" do
    Process.register(self(), WardrikCore.AgentTest)

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent(middleware: [Trace, ParkTools])
    :ok = WardrikCore.ask(agent, "hi")
    assert_receive {:trace, trace}
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    :ok = WardrikCore.resume(agent, %{"1" => :approve})
    assert_receive {:trace, ^trace}
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
  end

  test "ask/3 metadata travels with the message" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent()
    :ok = WardrikCore.ask(agent, "hi", %{from: "jon"})

    assert_receive {[:message, :queued], %{agent_id: ^id, message: %{metadata: %{from: "jon"}}}}
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    assert [%{metadata: %{from: "jon"}}, _answer] = WardrikCore.history(agent)
  end

  test "a turn acts on behalf of whoever asked, and each step says so" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent(principal: %Principal{id: "agent:triage"})
    :ok = WardrikCore.ask(agent, "hi", %{principal: %Principal{id: "user:maria"}})

    assert_receive {[:step, :stop],
                    %{
                      agent_id: ^id,
                      step: :generate,
                      attributes: %{
                        "enduser.id" => "user:maria",
                        "wardrik.agent.principal.id" => "agent:triage"
                      }
                    }}
  end

  test "a turn no one asked for acts as the agent itself" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent(principal: %Principal{id: "agent:triage"})
    :ok = WardrikCore.ask(agent, "hi")

    assert_receive {[:step, :stop],
                    %{
                      agent_id: ^id,
                      step: :generate,
                      attributes: %{"enduser.id" => "agent:triage"}
                    }}
  end

  test "whereis/1 finds a running agent by id" do
    {id, agent} = start_agent()

    assert ^agent = WardrikCore.whereis(id)
    assert nil == WardrikCore.whereis("no-such-agent")
  end

  test "keeps each conversation apart from its agent, whatever its ids hold" do
    id = "acme/triage %2F/x"
    on_exit(fn -> Enum.each([id, id <> "x"], &WardrikCore.delete/1) end)
    {^id, agent} = start_agent(agent_id: id)
    {^id, held} = start_agent(agent_id: id, conversation: "C1/1696.1234")

    refute held == agent
    assert ^held = WardrikCore.whereis({id, "C1/1696.1234"})
    assert ^agent = WardrikCore.whereis(id)
    assert nil == WardrikCore.whereis({id, "C1"})
    assert {id, nil} in WardrikCore.list()
    assert {id, "C1/1696.1234"} in WardrikCore.list()
    {other, _other} = start_agent(agent_id: id <> "x")

    keys = WardrikCore.list(WardrikCore, id)
    assert Enum.sort(keys) == [{id, nil}, {id, "C1/1696.1234"}]
    assert WardrikCore.list(WardrikCore, other) == [{other, nil}]
    assert %{agent_id: ^id, conversation: "C1/1696.1234"} = agent_state(held)
    assert WardrikCore.build_state_key(id) == "test/agents/acme%2Ftriage+%252F%2Fx"

    assert WardrikCore.build_state_key({id, "C1/1696.1234"}) ==
             "test/agents/acme%2Ftriage+%252F%2Fx/C1%2F1696.1234"

    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)
    :ok = WardrikCore.ask(held, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, conversation: "C1/1696.1234"}}

    assert :ok = WardrikCore.delete({id, "C1/1696.1234"})
    assert ^agent = WardrikCore.whereis(id)
  end

  test "start_agent/1 metadata reaches middleware" do
    Process.register(self(), WardrikCore.AgentTest)
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {_id, agent} = start_agent(middleware: [Trace], metadata: %{trace: 42})
    :ok = WardrikCore.ask(agent, "hi")

    assert_receive {:trace, 42}
  end

  test "start_agent/1 rejects options it doesn't know" do
    assert_raise ArgumentError, fn -> start_agent(not_an_option: true) end
  end

  test "configure/2 changes the model for the next turn" do
    expect(ReqLLM, :stream_text, fn "moonshotai:kimi-k3", _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent()
    assert :ok = WardrikCore.configure(agent, model: "moonshotai:kimi-k3", max_rounds: 3)

    :ok = WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    assert %{model: "moonshotai:kimi-k3", context: %{max_rounds: 3}} = agent_state(agent)
  end

  test "configure/2 rejects a bad model or option in the caller" do
    {_id, agent} = start_agent()

    assert_raise ArgumentError, fn -> WardrikCore.configure(agent, model: "nope:nope") end
    assert_raise ArgumentError, fn -> WardrikCore.configure(agent, not_an_option: true) end
    assert :idle = WardrikCore.status(agent)
  end

  test "configure/2 answers :not_running for an agent that stopped" do
    {id, agent} = start_agent()
    :ok = WardrikCore.delete({id, nil})

    assert {:error, :not_running} = WardrikCore.configure(agent, max_rounds: 3)
  end

  test "configure/2 answers :not_running for an agent that crashes before it answers" do
    agent =
      spawn(fn ->
        receive do
          {:"$gen_call", _from, {:configure, _settings}} -> exit(:store_dropped_the_read)
        end
      end)

    assert {:error, :not_running} = WardrikCore.configure(agent, max_rounds: 3)
  end

  test "configure/2 answers :timeout for an agent that doesn't answer in time" do
    agent =
      spawn_link(fn ->
        receive do
          :stop -> :ok
        end
      end)

    assert {:error, :timeout} = WardrikCore.configure(agent, max_rounds: 3)
  end

  test "list/1 includes every saved agent" do
    {id, _agent} = start_agent()

    assert {id, nil} in WardrikCore.list()
  end

  test "private data stays with the agent across turns and restarts" do
    Process.register(self(), WardrikCore.AgentTest)
    stub(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent(middleware: [Counter])

    for expected <- [1, 2] do
      :ok = WardrikCore.ask(agent, "hi")
      assert_receive {:turns, ^expected}
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
    end

    ref = Process.monitor(agent)
    Process.exit(agent, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, _reason}

    {^id, agent} = start_agent(agent_id: id, middleware: [Counter])
    :ok = WardrikCore.ask(agent, "hi")
    assert_receive {:turns, 3}
  end

  defmodule Careless do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Wardrik.Context{step: :turn} = context, next, _opts) do
      context = Wardrik.Context.put_private(context, :scratch, self())
      next.(context)
    end

    def call(%Wardrik.Context{step: :generate} = context, _next, _opts),
      do: {:park, :unkeepable, context}

    def call(context, next, _opts), do: next.(context)
  end

  test "a turn that would keep what the agent can't save fails, and the agent carries on" do
    Process.register(self(), WardrikCore.AgentTest)
    {id, agent} = start_agent(middleware: [Careless])

    :ok = WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :error, reason: reason}}

    assert reason ==
             "The turn can't wait: a reason to wait on needs a format, and this one has none."

    :ok = WardrikCore.ask(agent, "again")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :error}}
    assert Process.alive?(agent)
    assert WardrikCore.status(agent) == :idle
  end

  defmodule Unsaid do
    @moduledoc false
    @behaviour Wardrik.Format

    defstruct []

    @impl true
    def type, do: "test_unsaid"

    @impl true
    def version, do: 1

    @impl true
    def dump(%__MODULE__{}), do: %{}

    @impl true
    def load(1, %{}), do: {:ok, %__MODULE__{}}
  end

  defmodule Mute do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Wardrik.Context{step: :generate} = context, _next, _opts),
      do: {:park, %Unsaid{}, context}

    def call(context, next, _opts), do: next.(context)

    @impl true
    def formats, do: [Unsaid]
  end

  test "a turn waiting on a reason with no message for a person fails" do
    Process.register(self(), WardrikCore.AgentTest)
    {id, agent} = start_agent(middleware: [Mute])

    :ok = WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :error, reason: reason}}

    assert reason ==
             "The turn can't wait: WardrikCore.AgentTest.Unsaid gives no interrupt and message " <>
               "to show the person who decides."
  end

  test "context/1 gives the next turn's context, and a step run through it leaves history alone" do
    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("hello")} end)
    |> expect(:stream_text, fn _, [_system, _user, _assistant], _ ->
      {:ok, answer("A summary.")}
    end)

    {id, agent} = start_agent()
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    context = WardrikCore.context(agent)
    assert %{agent_id: ^id, capabilities: [Echo]} = context
    assert [:user, :assistant] = Enum.map(context.messages, & &1.role)

    summarizing = %{context | instructions: "Summarise.", tools: []}

    assert {:ok, summarized} =
             Wardrik.Context.run(summarizing, {:step, "summary"}, &WardrikCore.generate/1)

    assert ReqLLM.Response.text(summarized.response) == "A summary."
    history = WardrikCore.history(agent)
    assert [:user, :assistant] = Enum.map(history, & &1.role)
  end

  test "an unknown cast is ignored" do
    {_id, agent} = start_agent()

    GenServer.cast(agent, :not_a_request)

    assert nil == WardrikCore.get_parked(agent)
  end

  test "a parked turn is resumed through the public API" do
    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo", %{text: "a"})])} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    {id, agent} = start_agent(middleware: [ParkTools])

    assert {:error, :not_parked} = WardrikCore.resume(agent, %{"1" => :approve})

    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert {:tool_calls, [{%{id: "1"}, {:park, %WardrikCore.Test.NeedsApproval{}}}]} =
             WardrikCore.get_parked(agent)

    assert :ok = WardrikCore.resume(agent, %{"nope" => :approve})
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert :ok = WardrikCore.resume(agent, %{"1" => :approve})

    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

    assert %{state: :idle, parked: nil, in_flight: [], messages: messages} = agent_state(agent)
    assert [:user, :assistant, :tool, :assistant] = Enum.map(messages, & &1.role)
    assert nil == WardrikCore.get_parked(agent)
  end

  describe "a direct call" do
    test "runs the tool without the model, and the turn ends with its result" do
      reject(&ReqLLM.stream_text/3)
      {id, agent} = start_agent()

      call = %{"name" => "echo", "arguments" => %{"text" => "hello"}}
      :ok = WardrikCore.ask(agent, "Echo hello.", %{id: "m1", call: call})

      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}
      assert %{state: :idle, messages: [asked, called, result]} = agent_state(agent)
      assert asked.metadata.call == call
      assert [%ReqLLM.ToolCall{id: "call_m1"} = tool_call] = called.tool_calls
      assert ReqLLM.ToolCall.name(tool_call) == "echo"
      assert %{role: :tool, tool_call_id: "call_m1"} = result
      assert [%{text: "hello"}] = result.content
    end

    test "waits on a person, and ends when they answer" do
      reject(&ReqLLM.stream_text/3)
      {id, agent} = start_agent(middleware: [ParkTools])

      call = %{"name" => "echo", "arguments" => %{"text" => "hi"}}
      :ok = WardrikCore.ask(agent, "Echo hi.", %{id: "m2", call: call})
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

      assert :ok = WardrikCore.resume(agent, %{"call_m2" => {:deny, "Not now."}})
      assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :ok}}

      assert %{state: :idle, messages: [_asked, _called, result]} = agent_state(agent)
      assert [%{text: refused}] = result.content
      assert refused =~ "Not now."
    end

    test "is a turn of its own, apart from the messages queued with it" do
      pending = [
        ReqLLM.Context.user("one", %{id: "a"}),
        ReqLLM.Context.user("call", %{id: "b", call: %{"name" => "echo"}}),
        ReqLLM.Context.user("two", %{id: "c"})
      ]

      assert {[%{metadata: %{id: "a"}}], rest} = WardrikCore.Agent.State.next_batch(pending)

      assert {[%{metadata: %{id: "b"}}], [%{metadata: %{id: "c"}}]} =
               WardrikCore.Agent.State.next_batch(rest)
    end
  end

  test "a call the resumed turn still waits on is answered while the turn runs" do
    Process.register(self(), WardrikCore.AgentTest)

    ReqLLM
    |> expect(:stream_text, fn _, _, _ ->
      {:ok, calling([call("1", "block"), call("2", "echo", %{text: "b"})])}
    end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert [_user, _calls, %{content: [%{text: "released"}]}, %{content: [%{text: denied}]}] =
               messages

      assert denied =~ "Not now."
      {:ok, answer("done")}
    end)

    {id, agent} = start_agent(capabilities: [Echo, Blocking], middleware: [ParkTools])
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert :ok = WardrikCore.resume(agent, %{"1" => :approve})
    assert_receive {:tool_running, "1", tool}

    assert {:tool_calls, [{%{id: "2"}, {:park, %WardrikCore.Test.NeedsApproval{}}}]} =
             WardrikCore.get_parked(agent)

    assert :ok = WardrikCore.resume(agent, %{"2" => {:deny, "Not now."}}, %{by: "maria"})
    assert {:error, :not_parked} = WardrikCore.resume(agent, %{"1" => :approve})
    assert {:error, :not_parked} = WardrikCore.resume(agent, %{"2" => :approve})
    assert {:tool_calls, []} = WardrikCore.get_parked(agent)

    send(tool, :release)
    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :park}}
    assert_receive {[:turn, :start], %{agent_id: ^id, kind: :resume, metadata: %{by: "maria"}}}
    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :ok}}
  end

  test "an agent stopped while a resumed turn runs says it waits on the parked calls again" do
    Process.register(self(), WardrikCore.AgentTest)

    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "block")])} end)

    {id, agent} = start_agent(capabilities: [Blocking], middleware: [ParkTools])
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert :ok = WardrikCore.resume(agent, %{"1" => :approve})
    assert_receive {:tool_running, "1", _tool}
    assert :ok = WardrikCore.stop(agent)

    assert_receive {[:turn, :stop],
                    %{agent_id: ^id, kind: :resume, outcome: :park, reason: {:tool_calls, [_]}}}

    assert_receive {[:agent, :stop], %{agent_id: ^id}}

    {^id, agent} = start_agent(agent_id: id, capabilities: [Blocking], middleware: [ParkTools])
    assert_receive {[:agent, :start], %{agent_id: ^id, state: :due}}
    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :recover, outcome: :park}}
    assert {:tool_calls, [{%{id: "1"}, {:park, _reason}}]} = WardrikCore.get_parked(agent)
  end

  test "an agent lost while an approved call runs says that the call may have run" do
    Process.register(self(), WardrikCore.AgentTest)

    ReqLLM
    |> expect(:stream_text, fn _, _, _ ->
      {:ok, calling([call("1", "pay"), call("2", "pay")])}
    end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    settings = [capabilities: [Pay], middleware: [ParkTools]]
    {id, agent} = start_agent(settings)
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert :ok = WardrikCore.resume(agent, %{"1" => :approve})
    assert_receive {:tool_running, "1", _tool}
    ref = Process.monitor(agent)
    Process.exit(agent, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, :killed}

    {^id, agent} = start_agent([agent_id: id] ++ settings)

    assert_receive {[:turn, :stop],
                    %{agent_id: ^id, kind: :recover, outcome: :park, reason: reason}}

    assert {:tool_calls, [{%{id: "1"}, {:park, :in_doubt}}, {%{id: "2"}, {:park, waits}}]} =
             reason

    assert %WardrikCore.Test.NeedsApproval{} = waits
    assert WardrikCore.get_parked(agent) == reason
    refute_received {:tool_running, _id, _tool}

    denied = %{"1" => {:deny, "It was paid."}, "2" => {:deny, "No."}}
    assert :ok = WardrikCore.resume(agent, denied)
    assert_receive {[:turn, :stop], %{agent_id: ^id, kind: :resume, outcome: :ok}}
    refute_received {:tool_running, _id, _tool}
  end

  test "an agent lost while a call runs after a sign-in says that the call may have run" do
    Process.register(self(), WardrikCore.AgentTest)
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "pay")])} end)

    {id, agent} = start_agent(capabilities: [PayOnceSignedIn])
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert :ok = WardrikCore.resume(agent, %{})
    assert_receive {:tool_running, "1", _tool}
    ref = Process.monitor(agent)
    Process.exit(agent, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, :killed}

    {^id, _agent} = start_agent(agent_id: id, capabilities: [PayOnceSignedIn])

    assert_receive {[:turn, :stop],
                    %{agent_id: ^id, kind: :recover, outcome: :park, reason: reason}}

    assert {:tool_calls, [{%{id: "1"}, {:park, :in_doubt}}]} = reason
    refute_received {:tool_running, _id, _tool}
  end

  test "an agent stopped while it waits on a person emits no turn as it stops" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)

    {id, agent} = start_agent(middleware: [ParkTools])
    WardrikCore.ask(agent, "hi")
    assert_receive {[:turn, :stop], %{agent_id: ^id, outcome: :park}}

    assert :ok = WardrikCore.stop(agent)
    assert_receive {[:agent, :stop], %{agent_id: ^id}}
    refute_received {[:turn, :stop], %{agent_id: ^id}}
  end

  defp start_agent(opts \\ []) do
    {id, opts} =
      Keyword.pop_lazy(opts, :agent_id, fn -> "agent-#{System.unique_integer([:positive])}" end)

    {:ok, agent} =
      [agent_id: id, model: "anthropic:claude-haiku-4-5", capabilities: [Echo]]
      |> Keyword.merge(opts)
      |> WardrikCore.start_agent()

    {id, agent}
  end

  defp agent_state(agent), do: :sys.get_state(agent).user_state

  defp clock_jumps(agent) do
    send(agent, {:CHANGE, make_ref(), :time_offset, :clock_service, 0})
    _state = :sys.get_state(agent)
  end
end
