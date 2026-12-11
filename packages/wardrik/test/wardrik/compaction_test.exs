defmodule Wardrik.CompactionTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.Test.LLM

  alias Wardrik.Compaction
  alias Wardrik.Context

  @opts [window: 100]

  setup context do
    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)
    test = self()

    :telemetry.attach(
      context.test,
      [:wardrik, :conversation, :compacted],
      fn _name, _measurements, metadata, _config -> send(test, {:compacted, metadata}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(context.test) end)
    :ok
  end

  defp step(messages, fields \\ []) do
    struct!(
      Context.new(
        agent_id: "acme/digest",
        model: "anthropic:claude-haiku-4-5",
        step: :generate,
        span: WardrikCore.Span.root(),
        messages: messages
      ),
      fields
    )
  end

  defp run(context, opts \\ @opts), do: Compaction.call(context, &{:ok, &1}, opts)

  defp history do
    a = String.duplicate("a", 100)
    b = String.duplicate("b", 100)
    c = String.duplicate("c", 100)
    d = String.duplicate("d", 100)

    [
      ReqLLM.Context.user(a, %{labels: ["outside"]}),
      ReqLLM.Context.assistant(b),
      ReqLLM.Context.user(c),
      ReqLLM.Context.assistant(d),
      ReqLLM.Context.user("What now?")
    ]
  end

  test "summarises the older history once it passes at, keeping the latest word for word" do
    test = self()
    summary = %{answer("They talked.") | usage: %{input_tokens: 100, output_tokens: 3}}

    expect(ReqLLM, :stream_text, fn _model, [system | older], [{:tools, []} | _timeouts] ->
      send(test, {:summarising, system, older})
      {:ok, summary}
    end)

    assert {:ok, compacted} = run(step(history()), window: 200)

    assert_receive {:summarising, %{role: :system}, older}
    assert older == Enum.take(history(), 3)

    assert [%{role: :user, content: [%{text: text}]} | kept] = compacted.messages
    assert text =~ "They talked."
    assert Context.labels(compacted) == ["outside"]
    assert kept == Enum.drop(history(), 3)
    assert %{input_tokens: 100, output_tokens: 3} = compacted.measurements
    assert compacted.instructions == nil
    assert compacted.step == :generate

    assert_receive {:compacted,
                    %{agent_id: "acme/digest", messages_before: 5, messages_after: 3} = counts}

    assert counts.tokens_before > counts.tokens_after
  end

  test "compacts partway through a turn, cutting after a tool's result" do
    expect(ReqLLM, :stream_text, fn _model, [_system | older], _opts ->
      assert [%{role: :user}, %{role: :assistant}, %{role: :tool}] = older
      {:ok, answer("Read the first run.")}
    end)

    messages = [
      ReqLLM.Context.user("Why did CI fail?"),
      ReqLLM.Context.assistant("", tool_calls: [call("c1", "runs", %{})]),
      ReqLLM.Context.tool_result("c1", String.duplicate("r", 400)),
      ReqLLM.Context.assistant("", tool_calls: [call("c2", "logs", %{})]),
      ReqLLM.Context.tool_result("c2", "Failed in setup.")
    ]

    assert {:ok, %{messages: [_summary, second_call, result]}} =
             run(step(messages), window: 220)

    assert [%{id: "c2"}] = second_call.tool_calls
    assert result.role == :tool
  end

  test "summarises history too long for one summary in pieces, each carrying on from the last" do
    test = self()

    expect(ReqLLM, :stream_text, 2, fn _model, [_system | messages], _opts ->
      send(test, {:piece, messages})
      {:ok, answer("Summary #{length(messages)}.")}
    end)

    assert {:ok, %{messages: [summary | _kept]}} = run(step(history()))

    assert_receive {:piece, first}
    assert first == Enum.take(history(), 2)
    assert_receive {:piece, [%{content: [%{text: so_far}]} | second]}
    assert so_far =~ "Summary 2."
    assert second == Enum.slice(history(), 2, 2)
    assert [%{text: text}] = summary.content
    assert text =~ "Summary 3."
  end

  test "counts the tokens the last model call reported" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)
    last = %{answer("d") | usage: %{input_tokens: 90, output_tokens: 20}}
    small = [hd(history()), ReqLLM.Context.assistant("d"), ReqLLM.Context.user("What now?")]

    assert {:ok, %{messages: [_summary | _kept]}} =
             run(step(small, response: last), window: 200)
  end

  test "counts the instructions and tools before the first model call" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)

    short = [
      ReqLLM.Context.user("Hi."),
      ReqLLM.Context.assistant("Hello."),
      ReqLLM.Context.user("And?")
    ]

    long = String.duplicate("i", 400)

    assert {:ok, %{messages: [_summary | _kept]}} =
             run(step(short, instructions: long), window: 200)
  end

  test "summarises without itself, so the summary never compacts" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)
    context = step(history(), middleware: [{Compaction, window: 200}])

    assert {:ok, %{messages: [_summary | _kept]}} = run(context, window: 200)
  end

  test "keeps the latest step whole, however long it is" do
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)

    long = String.duplicate("e", 400)
    messages = history() ++ [ReqLLM.Context.assistant(long)]

    assert {:ok, %{messages: [_summary, %{role: :assistant}]}} =
             run(step(messages), window: 200)
  end

  test "leaves a history under at, a single message, and other steps be" do
    reject(&ReqLLM.stream_text/3)
    short = [ReqLLM.Context.user("Hi.")]
    assert {:ok, %{messages: ^short}} = run(step(short))

    long = String.duplicate("a", 400)
    one = [ReqLLM.Context.user(long)]
    assert {:ok, %{messages: ^one}} = run(step(one))

    turn = step(history(), step: :turn)
    assert {:ok, %{messages: messages}} = run(turn)
    assert messages == history()
  end

  test "leaves the history as it was when the summary fails" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:error, :timeout} end)
    assert {:ok, %{messages: messages}} = run(step(history()), window: 200)
    assert messages == history()
    refute_received {:compacted, _metadata}
  end

  test "reads the window from the model catalog where it isn't given" do
    reject(&ReqLLM.stream_text/3)
    assert {:ok, %{messages: messages}} = run(step(history()), [])
    assert messages == history()
  end

  test "is on unless a definition turns it off", context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    base = %{"model" => "anthropic:claude-haiku-4-5"}

    assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/a", base)
    assert {Compaction, []} in opts[:middleware]

    tuned = Map.put(base, "compaction", %{"at" => 0.5, "keep" => 0.2, "window" => 1000})
    assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/a", tuned)
    assert {Compaction, [at: 0.5, keep: 0.2, window: 1000]} in opts[:middleware]

    assert {:ok, opts} =
             Wardrik.Resolution.resolve(wardrik, "acme/a", Map.put(base, "compaction", false))

    refute Enum.any?(opts[:middleware], &match?({Compaction, _opts}, &1))
  end
end
