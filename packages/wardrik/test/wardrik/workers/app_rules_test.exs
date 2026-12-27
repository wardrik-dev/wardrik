defmodule Wardrik.Workers.AppRulesTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Policy.AppRule
  alias Wardrik.Policy.Origin
  alias Wardrik.Testing.Model

  setup :start_wardrik

  setup %{wardrik: wardrik} do
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{scope: owner(wardrik)}
  end

  @refund %{
    "name" => "refund",
    "description" => "Refunds an order.",
    "inputSchema" => %{"type" => "object", "properties" => %{"amount" => %{"type" => "integer"}}}
  }

  @refunded %{"result" => %{"content" => [%{"type" => "text", "text" => "Refunded."}]}}

  defp serve_worker(wardrik, owners, decide) do
    test = self()
    scope = build_limited_scope(wardrik, "acme/@shop", roles: [:worker], agents_of: owners)

    worker =
      spawn_link(fn ->
        :ok = Wardrik.Workers.offer(scope, [@refund])
        :ok = Wardrik.Workers.offer_app_rules(scope, ["refunds"])
        send(test, {:offered, self()})
        serve(test, decide)
      end)

    assert_receive {:offered, ^worker}
    worker
  end

  defp serve(test, decide) do
    receive do
      {Wardrik.Workers, :decide, call, body} ->
        send(test, {:decide, body})
        answer(call, decide.(body))
        serve(test, decide)

      {Wardrik.Workers, :call, call, name, arguments, _meta} ->
        send(test, {:called, name, arguments})
        Wardrik.Workers.answer(call, @refunded)
        serve(test, decide)

      {Wardrik.Workers, :cancel, _call} ->
        send(test, :cancelled)
        serve(test, decide)
    end
  end

  defp answer(_call, :silent), do: :ok
  defp answer(call, decision), do: Wardrik.Workers.answer(call, %{"result" => decision})

  defp define(scope, id, settings) do
    policy = Wardrik.Policy.new!(default: :ask, app_rules: %{refunds: settings})

    {:ok, agent} =
      Wardrik.Agent.define(scope, id,
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"],
        policy: policy
      )

    agent
  end

  defp ask_refund(fake, scope, agent) do
    Model.answer(fake, [
      calling([call("call_1", "workers__refund", %{"amount" => 12_000})]),
      answer("Done.")
    ])

    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A1.")
    until("wardrik.tool_call.decided")
  end

  test "a worker's app rule allows a call that no entry names, and the call runs", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    serve_worker(wardrik, ["acme"], fn _body -> %{"effect" => "allow"} end)
    agent = define(scope, "acme/refunder", tools: ["workers/refund"])

    assert %{"data" => %{"decision" => decision}} = ask_refund(fake, scope, agent)
    assert decision == %{"effect" => "allow", "cause" => "rule", "app_rule" => "refunds"}

    assert_receive {:decide, body}

    assert %{
             "app_rule" => "refunds",
             "agent" => "acme/refunder",
             "call" => %{"id" => "call_1", "name" => "workers/refund"},
             "labels" => []
           } = body

    assert body["run"] =~ ~r/^[0-9a-f]{32}$/
    assert_receive {:called, "refund", %{"amount" => 12_000}}
    until("wardrik.run.completed")
  end

  test "a worker's app rule asks a person, or refuses the call", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    test = self()

    serve_worker(wardrik, ["acme"], fn _body ->
      send(test, :asked)

      receive do
        {:answer, decision} -> decision
      end
    end)

    asking = define(scope, "acme/asking", [])
    Model.answer(fake, [calling([call("call_1", "workers__refund", %{})])])
    {:ok, _message} = Wardrik.Agent.ask(scope, asking, "Refund A1.")
    assert_receive :asked
    send(find_worker(wardrik), {:answer, %{"effect" => "ask", "message" => "Over $100."}})

    assert %{"data" => %{"decision" => %{"effect" => "ask", "app_rule" => "refunds"}}} =
             until("wardrik.tool_call.decided")

    assert %{"data" => %{"interrupts" => [%{"reason" => "tool_approval"}]}} =
             until("wardrik.run.interrupted")

    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: asking, interrupt: "call_1")
    assert_receive {:called, "refund", _arguments}, 5_000
    refute_received :asked

    denying = define(scope, "acme/denying", [])

    Model.answer(fake, [
      calling([call("call_2", "workers__refund", %{})]),
      answer("I can't.")
    ])

    {:ok, _message} = Wardrik.Agent.ask(scope, denying, "Refund A2.")
    assert_receive :asked
    send(find_worker(wardrik), {:answer, %{"effect" => "deny", "message" => "Finance only."}})

    assert %{"data" => %{"reason" => "Finance only."}} = until("wardrik.tool_call.denied")
    refute_received {:called, "refund", _arguments}
  end

  test "applies on_failure when no worker answers, or the worker answers too late", %{
    wardrik: wardrik
  } do
    request = request()
    opts = [wardrik: wardrik.name, timeout: 50]

    assert {:error, "no tool worker answers it now"} = Wardrik.Workers.decide(request, opts)

    serve_worker(wardrik, ["acme"], fn _body -> :silent end)

    assert {:error, "it didn't answer within 50 milliseconds"} =
             Wardrik.Workers.decide(request, opts)

    assert_receive :cancelled
  end

  test "answers only for the agents its worker may serve", %{wardrik: wardrik} do
    serve_worker(wardrik, ["globex"], fn _body -> %{"effect" => "allow"} end)

    assert {:error, "no tool worker answers it now"} =
             Wardrik.Workers.decide(request(), wardrik: wardrik.name, timeout: 1000)
  end

  test "says when a worker's answer doesn't read", %{wardrik: wardrik} do
    serve_worker(wardrik, ["acme"], fn
      %{"call" => %{"id" => "call_1"}} -> %{"effect" => "maybe"}
      _body -> :silent
    end)

    opts = [wardrik: wardrik.name, timeout: 1000]

    assert {:error, "its answer has no effect of allow, ask or deny"} =
             Wardrik.Workers.decide(request(), opts)
  end

  test "a worker that goes away mid-request leaves the agent running, once and four times", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    agent = define(scope, "acme/steady", on_failure: :deny)
    agents = Wardrik.agents(wardrik)

    pids =
      for n <- 1..5 do
        worker = serve_worker(wardrik, ["acme"], fn _body -> exit(:gone) end)
        Process.unlink(worker)

        Model.answer(fake, [
          calling([call("call_#{n}", "workers__refund", %{})]),
          answer("I couldn't.")
        ])

        {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A#{n}.")

        assert %{"data" => %{"reason" => reason}} = until("wardrik.tool_call.denied")
        assert reason =~ "the tool worker went away before it answered"
        until("wardrik.run.completed")
        pid = WardrikCore.whereis(agents, "acme/steady")
        assert is_pid(pid) and Process.alive?(pid)
        pid
      end

    assert [_pid] = Enum.uniq(pids)
  end

  defp find_worker(wardrik) do
    [{worker, _meta}] =
      wardrik
      |> Wardrik.Workers.group()
      |> Group.members("app_rules")

    worker
  end

  defp request do
    %AppRule.Request{
      app_rule: "refunds",
      name: "workers__refund",
      arguments: %{},
      labels: [],
      origin: %Origin{call: "call_1", agent: "acme/triage"}
    }
  end
end
