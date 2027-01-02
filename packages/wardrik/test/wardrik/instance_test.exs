defmodule Wardrik.InstanceTest do
  use ExUnit.Case, async: false
  use Mimic

  import Wardrik.Test.LLM

  alias Wardrik.Test.Instance

  setup :set_mimic_global

  setup do
    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Done.")} end)
    :ok
  end

  test "starts as a module, is reached by its name, and sends kept events to its sinks" do
    start_supervised!(
      {Instance,
       sinks: [{Wardrik.Test.Sunk, test: self()}],
       listeners: [{Wardrik.Test.Runs, test: self(), agents: ["me/assistant"]}]}
    )

    assert %Wardrik{deployment: "from-init"} = Wardrik.Instance.fetch!(Instance)

    me = Instance.as("me")
    assert %Wardrik.Scope{wardrik: Instance} = me

    {:ok, agent} = Wardrik.Agent.define(me, "me/assistant", model: "anthropic:claude-haiku-4-5")
    assert {:ok, %Wardrik.Reply{text: _text}} = Wardrik.Agent.reply(me, agent, "Hi")

    assert_receive {:sunk, %Wardrik.Event{type: "wardrik.run.completed", agent: "me/assistant"}}

    assert_receive {:handled, %Wardrik.Event{type: "wardrik.run.completed"},
                    %Wardrik.Listener{cursor: cursor}},
                   1000

    assert is_binary(cursor)
    refute_received {:sunk, %Wardrik.Event{type: "wardrik.message.delta"}}
  end

  test "follows only the agents a listener names, by their exact IDs" do
    start_supervised!(
      {Instance, listeners: [{Wardrik.Test.Runs, test: self(), agents: ["me/elsewhere"]}]}
    )

    me = Instance.as("me")
    {:ok, agent} = Wardrik.Agent.define(me, "me/assistant", model: "anthropic:claude-haiku-4-5")
    assert {:ok, %Wardrik.Reply{}} = Wardrik.Agent.reply(me, agent, "Hi")

    refute_receive {:handled, _event, _listener}, 200
  end

  test "takes its options as it starts, over its config" do
    start_supervised!({Instance, deployment: "given"})
    assert %Wardrik{deployment: "given"} = Wardrik.Instance.fetch!(Instance)
  end

  test "can't be reached by its name once it stops" do
    start_supervised!({Instance, deployment: "given"})
    assert {:ok, %Wardrik{deployment: "given"}} = Wardrik.Instance.fetch(Instance)

    :ok = stop_supervised(Instance)

    assert Wardrik.Instance.fetch(Instance) == :error

    assert_raise ArgumentError, ~r/^Wardrik.Test.Instance isn't started/, fn ->
      Wardrik.Instance.fetch!(Instance)
    end
  end

  describe "two runtimes in one VM" do
    setup do
      store = Wardrik.Test.Store.new(:two_runtimes_store)
      start_supervised!({Wardrik.Store, store})
      %{store: store}
    end

    test "can't use the same store and scope", %{store: store} do
      start_supervised!({Instance, store: store})

      assert {:error, {{:shutdown, {:failed_to_start_child, Wardrik.Instance, reason}}, _child}} =
               start_second(store)

      assert {:EXIT, {%ArgumentError{message: message}, _stack}} = reason
      assert message =~ "Wardrik.Test.Second can't use the same store as Wardrik.Test.Instance"
      assert message =~ "Wardrik.Store.scope"
    end

    test "can use the same store once the first one stops", %{store: store} do
      start_supervised!({Instance, store: store})
      :ok = stop_supervised(Instance)

      assert {:ok, _pid} = start_second(store)
    end

    test "keep agents with the same ID apart when each has its own scope", %{store: store} do
      start_supervised!({Instance, store: Wardrik.Store.scope(store, "support")})
      assert {:ok, _pid} = start_second(Wardrik.Store.scope(store, "ops"))

      support = Instance.as("me")
      ops = Wardrik.as(Wardrik.Test.Second, "me")
      {:ok, _agent} = Wardrik.Agent.define(support, "me/a", model: "anthropic:claude-haiku-4-5")
      {:ok, _agent} = Wardrik.Agent.define(support, "me/b", model: "anthropic:claude-haiku-4-5")
      {:ok, _agent} = Wardrik.Agent.define(ops, "me/a", model: "anthropic:claude-haiku-4-5")

      for scope <- [support, ops, support, ops],
          do: assert({:ok, %Wardrik.Reply{}} = Wardrik.Agent.reply(scope, "me/a", "Hi"))

      assert list_ids(support) == ["me/a", "me/b"]
      assert list_ids(ops) == ["me/a"]
    end

    test "can't have the same name, which a restart uses again", %{store: store} do
      start_supervised!({Instance, store: store})
      wardrik = Wardrik.Instance.fetch!(Instance)

      assert {:error, {:already_started, _pid}} = Wardrik.Instance.start_link(wardrik)
    end
  end

  defp start_second(store) do
    start_supervised(
      {Wardrik,
       name: Wardrik.Test.Second,
       store: store,
       authorizer: {Wardrik.Test.Allow, []},
       resolver: {Wardrik.Test.Owned, Wardrik.Test.Second}}
    )
  end

  defp list_ids(scope) do
    {:ok, agents} = Wardrik.Agents.list(scope)

    agents
    |> Enum.map(& &1.id)
    |> Enum.sort()
  end

  test "says which Wardrik a listener follows isn't started" do
    assert {:error, {{:EXIT, {%ArgumentError{message: message}, _stack}}, _child}} =
             start_supervised(
               {Wardrik.Test.Runs,
                wardrik: Nowhere.Wardrik, agents: ["me/assistant"], test: self()}
             )

    assert message =~ "Nowhere.Wardrik isn't started"
  end
end
