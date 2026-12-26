defmodule WardrikGatewayTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context

  @haiku "anthropic:claude-haiku-4-5-20251001"
  @mini "openai:gpt-4o-mini"
  @glm "zai:glm-5.1"
  @turbo "zai_coding_plan:glm-5-turbo"
  @plan "zai_coding_plan:glm-5.3"
  @flash "zai_coding_plan:glm-5.3-flash"

  setup context do
    name = :"gateway #{context.test}"
    opts = Map.get(context, :gateway, fallbacks: %{@haiku => [@mini, @glm]})
    start_supervised!({WardrikGateway, [name: name] ++ opts})

    test = self()
    events = [:failover, :overflow, :limited, :breaker_opened, :breaker_closed]

    :telemetry.attach_many(
      name,
      Enum.map(events, &[:wardrik_gateway, &1]),
      fn event, measurements, metadata, _config ->
        send(test, {event, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(name) end)
    %{gateway: name}
  end

  defp generate(gateway, answers) do
    {:ok, queue} = Agent.start_link(fn -> answers end)
    context = %{Context.new(agent_id: "acme/triage", model: @haiku) | step: :generate}

    WardrikGateway.call(context, fn context -> answer(queue, context) end, gateway)
  end

  defp answer(queue, context) do
    send(self(), {:called, context.model})

    case Agent.get_and_update(queue, fn [next | rest] -> {next, rest} end) do
      :ok -> {:ok, %{context | response: response()}}
      :bare -> {:ok, context}
      {status, headers} -> {:error, %ReqLLM.Error.API.Request{status: status, headers: headers}}
      status -> {:error, %ReqLLM.Error.API.Request{status: status, reason: "down"}}
    end
  end

  defp response do
    %ReqLLM.Response{
      id: "r",
      model: "m",
      context: nil,
      message: ReqLLM.Context.assistant("Hi."),
      usage: %{input_tokens: 10, output_tokens: 5}
    }
  end

  # Starts a call to `@turbo` in a process of its own. Each model call it makes sends
  # `{:calling, pid, model}` and waits for `{:answer, answer}`.
  defp start_call(gateway) do
    test = self()
    context = %{Context.new(agent_id: "acme/triage", model: @turbo) | step: :generate}

    spawn(fn ->
      next = fn context ->
        send(test, {:calling, self(), context.model})

        receive do
          {:answer, :ok} -> {:ok, %{context | response: response()}}
          {:answer, :park} -> {:park, :approval, context}
          {:answer, status} -> {:error, %ReqLLM.Error.API.Request{status: status, reason: "down"}}
        end
      end

      send(test, {:done, self(), WardrikGateway.call(context, next, gateway)})
    end)
  end

  defp finish(call, answer) do
    send(call, {:answer, answer})
    assert_receive {:done, ^call, result}
    result
  end

  defp trace_admissions(gateway) do
    gateway
    |> Process.whereis()
    |> :erlang.trace(true, [:receive])
  end

  # Waits until the gateway has taken `call`'s request to go, which `trace_admissions/1` shows.
  defp await_request(gateway, call) do
    assert_receive {:trace, _gateway, :receive, {:"$gen_call", {^call, _tag}, {:admit, _, _}}}
    :sys.get_state(gateway)
  end

  test "passes a step other than a model call straight through", %{gateway: gateway} do
    context = %{Context.new(agent_id: "acme/triage", model: @haiku) | step: :turn}
    assert {:ok, ^context} = WardrikGateway.call(context, &{:ok, &1}, gateway)
  end

  test "moves a failed call to the next model, and stays on it", %{gateway: gateway} do
    assert {:ok, %Context{model: @mini}} = generate(gateway, [503, :ok])
    assert_received {:called, @haiku}
    assert_received {:called, @mini}

    assert_received {[:wardrik_gateway, :failover], %{},
                     %{from: @haiku, to: @mini, agent_id: "acme/triage"}}
  end

  @tag gateway: [endpoints: ["proxy"], fallbacks: %{@haiku => ["proxy"]}]
  test "moves a failed call to an endpoint", %{gateway: gateway} do
    assert {:ok, %Context{model: "proxy"}} = generate(gateway, [503, :ok])
  end

  test "answers a failure a retry won't fix at once", %{gateway: gateway} do
    assert {:error, %ReqLLM.Error.API.Request{status: 400}} = generate(gateway, [400])
    refute_received {:called, @mini}
  end

  test "answers the last failure once every model failed", %{gateway: gateway} do
    assert {:error, %ReqLLM.Error.API.Request{status: 529}} = generate(gateway, [503, 429, 529])
  end

  @tag gateway: [breaker: [failures: 1, open_for: 60_000], wait: 0]
  test "skips an open model, and answers Unavailable when none can take the call in time", %{
    gateway: gateway
  } do
    assert {:error, %ReqLLM.Error.API.Request{status: 503}} = generate(gateway, [503])
    assert_received {:called, @haiku}
    assert_receive {[:wardrik_gateway, :breaker_opened], %{}, %{model: @haiku}}

    assert {:error, %WardrikGateway.Unavailable{models: [@haiku]} = unavailable} =
             generate(gateway, [:ok])

    assert Exception.message(unavailable) =~ @haiku
    refute_received {:called, _model}
  end

  @tag gateway: []
  test "holds a call until its provider has room, when no fallback has any", %{gateway: gateway} do
    GenServer.cast(gateway, {:report, make_ref(), @haiku, {:limited, 50}})
    assert {:ok, _context} = generate(gateway, [:ok])
    assert_received {[:wardrik_gateway, :limited], %{wait: wait}, %{model: @haiku}}
    assert wait in 1..50
  end

  test "holds a provider as long as its 429 says, from either header shape", %{gateway: gateway} do
    for {headers, held} <- [
          {[{"retry-after", "7"}], 7_000},
          {%{"retry-after" => ["9"]}, 9_000},
          {[{"retry-after", "Wed, 21 Oct 2026 07:28:00 GMT"}], 1_000},
          {nil, 1_000}
        ] do
      fresh = :"#{gateway} #{held} #{inspect(headers)}"
      start_supervised!({WardrikGateway, name: fresh}, id: fresh)
      assert {:error, %{status: 429}} = generate(fresh, [{429, headers}])
      _plan = GenServer.call(fresh, {:plan, @haiku})
      deadline = System.monotonic_time(:millisecond) + held

      assert {:go, @haiku, %{hold: hold}} = GenServer.call(fresh, {:admit, [@haiku], deadline})
      assert hold in (held - 100)..held
    end
  end

  test "counts no tokens for a call that answered none", %{gateway: gateway} do
    assert {:ok, %Context{model: @haiku}} = generate(gateway, [:bare])
  end

  test "takes new settings while it runs, as its schema says", %{gateway: gateway} do
    assert Keyword.has_key?(WardrikGateway.schema().schema, :fallbacks)
    :ok = WardrikGateway.configure(gateway, fallbacks: %{@haiku => [@glm]})
    assert {:ok, %Context{model: @glm}} = generate(gateway, [503, :ok])
  end

  @tag gateway: [
         max_concurrency: %{@turbo => 1, @plan => 30},
         fallbacks: %{@turbo => [@plan, @flash]}
       ]
  test "sends a call past a full model to the next one, without waiting", %{gateway: gateway} do
    first = start_call(gateway)
    assert_receive {:calling, ^first, @turbo}

    second = start_call(gateway)
    assert_receive {:calling, ^second, @plan}

    assert_received {[:wardrik_gateway, :overflow], %{},
                     %{from: @turbo, to: @plan, agent_id: "acme/triage"}}

    refute_received {[:wardrik_gateway, :limited], _measurements, _metadata}

    assert {:ok, %Context{model: @plan}} = finish(second, :ok)
    assert {:ok, %Context{model: @turbo}} = finish(first, :ok)
  end

  @tag gateway: [max_concurrency: %{@turbo => 1, @plan => 1}, fallbacks: %{@turbo => [@plan]}]
  test "queues a call while every model is full, and gives a freed slot to the oldest waiter", %{
    gateway: gateway
  } do
    trace_admissions(gateway)
    turbo = start_call(gateway)
    assert_receive {:calling, ^turbo, @turbo}
    plan = start_call(gateway)
    assert_receive {:calling, ^plan, @plan}

    older = start_call(gateway)
    await_request(gateway, older)
    younger = start_call(gateway)
    await_request(gateway, younger)
    refute_received {:calling, _call, _model}

    assert {:ok, _context} = finish(plan, :ok)
    assert_receive {:calling, ^older, @plan}
    refute_received {:calling, ^younger, _model}

    assert {:ok, _context} = finish(turbo, :ok)
    assert_receive {:calling, ^younger, @turbo}

    assert {:ok, %Context{model: @plan}} = finish(older, :ok)
    assert {:ok, %Context{model: @turbo}} = finish(younger, :ok)
  end

  @tag gateway: [max_concurrency: %{@turbo => 1}]
  test "frees the slot of a call whose process is killed", %{gateway: gateway} do
    trace_admissions(gateway)
    holder = start_call(gateway)
    assert_receive {:calling, ^holder, @turbo}
    waiter = start_call(gateway)
    await_request(gateway, waiter)

    Process.exit(holder, :kill)
    assert_receive {:calling, ^waiter, @turbo}
    assert {:ok, _context} = finish(waiter, :ok)
  end

  @tag gateway: [max_concurrency: %{@turbo => 1}]
  test "frees the slot of a call that parks", %{gateway: gateway} do
    trace_admissions(gateway)
    holder = start_call(gateway)
    assert_receive {:calling, ^holder, @turbo}
    waiter = start_call(gateway)
    await_request(gateway, waiter)

    assert {:park, :approval, _context} = finish(holder, :park)
    assert_receive {:calling, ^waiter, @turbo}
    assert {:ok, _context} = finish(waiter, :ok)
  end

  @tag gateway: [max_concurrency: %{@turbo => 1, @plan => 1}, fallbacks: %{@turbo => [@plan]}]
  test "frees the first model's slot when a call fails over", %{gateway: gateway} do
    first = start_call(gateway)
    assert_receive {:calling, ^first, @turbo}
    send(first, {:answer, 503})
    assert_receive {:calling, ^first, @plan}

    second = start_call(gateway)
    assert_receive {:calling, ^second, @turbo}

    assert {:ok, %Context{model: @plan}} = finish(first, :ok)
    assert {:ok, %Context{model: @turbo}} = finish(second, :ok)
  end

  @tag gateway: [max_concurrency: %{@plan => 1}]
  test "never limits a model max_concurrency leaves out", %{gateway: gateway} do
    calls = for _call <- 1..3, do: start_call(gateway)
    for call <- calls, do: assert_receive({:calling, ^call, @turbo})
    for call <- calls, do: assert({:ok, _context} = finish(call, :ok))
  end

  @tag gateway: [max_concurrency: %{@turbo => 1}]
  test "keeps calls in flight when its settings change, and lets waiters in when they allow more",
       %{gateway: gateway} do
    trace_admissions(gateway)
    holder = start_call(gateway)
    assert_receive {:calling, ^holder, @turbo}

    :ok = WardrikGateway.configure(gateway, max_concurrency: %{@turbo => 1})
    waiter = start_call(gateway)
    await_request(gateway, waiter)
    refute_received {:calling, ^waiter, _model}

    :ok = WardrikGateway.configure(gateway, max_concurrency: %{@turbo => 2})
    assert_receive {:calling, ^waiter, @turbo}

    assert {:ok, _context} = finish(holder, :ok)
    assert {:ok, _context} = finish(waiter, :ok)
  end
end
