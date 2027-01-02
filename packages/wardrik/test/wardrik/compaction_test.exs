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

  defp build_context(messages, fields \\ []) do
    span = WardrikCore.Span.root()

    [
      agent_id: "acme/digest",
      model: "anthropic:claude-haiku-4-5",
      step: :generate,
      span: span,
      messages: messages
    ]
    |> Context.new()
    |> struct!(fields)
  end

  defp run(context, opts \\ @opts), do: Compaction.call(context, &{:ok, &1}, opts)

  defp build_history do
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

    expect(ReqLLM, :stream_text, fn _model, messages, [{:tools, []} | _timeouts] ->
      send(test, {:summarising, messages})
      {:ok, summary}
    end)

    history = build_history()
    context = build_context(history)
    assert {:ok, compacted} = run(context, window: 200)

    assert_receive {:summarising, messages}
    {older, [ask]} = Enum.split(messages, -1)
    assert older == Enum.take(history, 3)
    assert [%{text: "Summarise the conversation" <> _rest}] = ask.content

    assert [%{role: :user, content: [%{text: text}]} | kept] = compacted.messages
    assert text =~ "They talked."
    assert Context.labels(compacted) == ["outside"]
    assert kept == Enum.drop(history, 3)
    assert %{input_tokens: 100, output_tokens: 3} = compacted.measurements
    assert compacted.instructions == nil
    assert compacted.step == :generate

    assert_receive {:compacted,
                    %{agent_id: "acme/digest", messages_before: 5, messages_after: 3} = counts}

    assert counts.tokens_before > counts.tokens_after
  end

  test "keeps the newest of the notes that the summarised messages showed" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("They talked.")} end)
    [first, reply, second | latest] = build_history()
    first = put_in(first.metadata[:notes], %{"today" => "Monday", "workspace" => "MEMORY.md"})
    second = put_in(second.metadata[:notes], %{"today" => "Tuesday"})

    context = build_context([first, reply, second | latest])
    assert {:ok, %{messages: [summary | _kept]}} = run(context, window: 200)
    assert summary.metadata.notes == %{"today" => "Tuesday", "workspace" => "MEMORY.md"}
  end

  test "compacts partway through a turn, cutting after a tool's result and keeping the request" do
    expect(ReqLLM, :stream_text, fn _model, messages, _opts ->
      assert [%{role: :user}, %{role: :assistant}, %{role: :tool}, %{role: :user}] = messages
      {:ok, answer("Read the first run.")}
    end)

    runs = call("c1", "runs", %{})
    logs = call("c2", "logs", %{})
    long = String.duplicate("r", 400)

    messages = [
      ReqLLM.Context.user("Why did CI fail?"),
      ReqLLM.Context.assistant("", tool_calls: [runs]),
      ReqLLM.Context.tool_result("c1", long),
      ReqLLM.Context.assistant("", tool_calls: [logs]),
      ReqLLM.Context.tool_result("c2", "Failed in setup.")
    ]

    context = build_context(messages)

    assert {:ok, %{messages: [_summary, request, second_call, result]}} =
             run(context, window: 220)

    [first | _rest] = messages
    assert request == first
    assert [%{id: "c2"}] = second_call.tool_calls
    assert result.role == :tool
  end

  test "summarises history too long for one summary in pieces, each carrying on from the last" do
    test = self()

    expect(ReqLLM, :stream_text, 2, fn _model, messages, _opts ->
      send(test, {:piece, messages})
      count = length(messages)
      {:ok, answer("Summary #{count}.")}
    end)

    history = build_history()
    context = build_context(history)
    assert {:ok, %{messages: [summary | _kept]}} = run(context)

    assert_receive {:piece, first}
    assert Enum.drop(first, -1) == Enum.take(history, 2)
    assert_receive {:piece, [%{content: [%{text: so_far}]} | second]}
    assert so_far =~ "Summary 3."
    assert Enum.drop(second, -1) == Enum.slice(history, 2, 2)
    assert [%{text: text}] = summary.content
    assert text =~ "Summary 4."
  end

  test "counts the tokens the last model call reported" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)
    last = %{answer("d") | usage: %{input_tokens: 90, output_tokens: 20}}
    long = String.duplicate("a", 200)
    first = ReqLLM.Context.user(long)
    small = [first, ReqLLM.Context.assistant("d"), ReqLLM.Context.user("What now?")]

    context = build_context(small, response: last)

    assert {:ok, %{messages: [_summary | _kept]}} =
             run(context, window: 200)
  end

  test "counts only the history before a turn's first model call, since a host may send fewer tools" do
    reject(&ReqLLM.stream_text/3)

    short = [
      ReqLLM.Context.user("Hi."),
      ReqLLM.Context.assistant("Hello."),
      ReqLLM.Context.user("And?")
    ]

    long = String.duplicate("i", 400)
    tool = Wardrik.Tool.new!(name: "runs", description: long, schema: [], run: &{:ok, &1})
    context = build_context(short, instructions: long, tools: [tool])

    assert {:ok, %{messages: ^short}} = run(context, window: 200)
  end

  test "skips a summary that would save little, until the prompt nearly fills the window" do
    test = self()

    stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
      send(test, :summarising)
      {:ok, answer("Earlier.")}
    end)

    history = build_history()
    opts = [at: 0.25, window: 1000]

    most_is_tools = %{answer("d") | usage: %{input_tokens: 600, output_tokens: 0}}
    context = build_context(history, response: most_is_tools)
    assert {:ok, %{messages: ^history}} = run(context, opts)
    refute_received :summarising

    nearly_full = %{answer("d") | usage: %{input_tokens: 950, output_tokens: 0}}
    hi = ReqLLM.Context.user("Hi.")
    short = List.duplicate(hi, 100)
    context = build_context(history ++ short, response: nearly_full)
    assert {:ok, %{messages: [_summary | _kept]}} = run(context, [keep: 0.1] ++ opts)
    assert_received :summarising
  end

  test "summarises with its own model and options, then answers with the agent's" do
    test = self()

    expect(ReqLLM, :stream_text, fn model, _messages, opts ->
      send(test, {:summarising, model, opts})
      {:ok, answer("Earlier.")}
    end)

    history = build_history()
    context = build_context(history, model_options: [temperature: 0.9, max_tokens: 100])

    opts = [
      window: 200,
      model: "openai:gpt-5-mini",
      model_options: [temperature: 0.2, reasoning_effort: :low]
    ]

    assert {:ok, compacted} = run(context, opts)
    assert [%{role: :user} | _kept] = compacted.messages
    assert compacted.model == "anthropic:claude-haiku-4-5"
    assert compacted.model_options == [temperature: 0.9, max_tokens: 100]

    assert_receive {:summarising, "openai:gpt-5-mini", sent}
    assert sent[:temperature] == 0.2
    assert sent[:reasoning_effort] == :low
    assert sent[:max_tokens] == 100
  end

  test "leaves the summary's tokens, which its own event reports, out of the answer's event" do
    summary = %{answer("They talked.") | usage: %{input_tokens: 100, output_tokens: 3}}
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, summary} end)

    history = build_history()
    context = build_context(history, measurements: %{input_tokens: 5})
    assert {:ok, compacted} = run(context, window: 200)

    assert %{input_tokens: 105, output_tokens: 3} = compacted.measurements
    assert %{input_tokens: 5, output_tokens: 0} = Context.drop_reported(compacted.measurements)
  end

  test "summarises without itself, so the summary never compacts" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)
    history = build_history()
    context = build_context(history, middleware: [{Compaction, window: 200}])

    assert {:ok, %{messages: [_summary | _kept]}} = run(context, window: 200)
  end

  test "keeps the latest step whole, however long it is" do
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)

    long = String.duplicate("e", 400)
    answer = ReqLLM.Context.assistant(long)
    messages = build_history() ++ [answer]

    context = build_context(messages)

    assert {:ok, %{messages: [_summary, %{role: :user} = request, %{role: :assistant}]}} =
             run(context, window: 200)

    assert [%{text: "What now?"}] = request.content
  end

  test "leaves a history under at, a single message, and other steps be" do
    reject(&ReqLLM.stream_text/3)
    short = [ReqLLM.Context.user("Hi.")]
    context = build_context(short)
    assert {:ok, %{messages: ^short}} = run(context)

    long = String.duplicate("a", 400)
    one = [ReqLLM.Context.user(long)]
    context = build_context(one)
    assert {:ok, %{messages: ^one}} = run(context)

    history = build_history()
    context = build_context(history, step: :turn)
    assert {:ok, %{messages: ^history}} = run(context)
  end

  test "sends the agent's instructions and tools, so the summary starts with the cached prompt" do
    test = self()
    tool = Wardrik.Tool.new!(name: "runs", description: "Lists runs", schema: [], run: &{:ok, &1})

    expect(ReqLLM, :stream_text, fn _model, [system | _rest], [{:tools, tools} | _timeouts] ->
      send(test, {:summarising, system, tools})
      {:ok, answer("Earlier.")}
    end)

    history = build_history()
    context = build_context(history, instructions: "You watch CI.", tools: [tool])
    assert {:ok, %{instructions: "You watch CI."}} = run(context, window: 200)

    assert_receive {:summarising, system, [%{name: "runs"}]}
    assert [%{text: "You watch CI."}] = system.content
  end

  test "leaves the history as it was when the summary comes back empty" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("")} end)
    history = build_history()
    context = build_context(history)
    assert {:ok, %{messages: ^history}} = run(context, window: 200)
    refute_received {:compacted, _metadata}
  end

  test "summarises and calls the model once more when the provider says the prompt is too long" do
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("Earlier.")} end)
    test = self()
    history = build_history()
    context = build_context(history)

    rejections = [
      %ReqLLM.Error.API.Request{reason: "Too long", kind: :context_length_exceeded},
      %ReqLLM.Error.API.Request{reason: "Request too large", status: 413},
      %ReqLLM.Error.API.Request{reason: "Over", status: 400, provider_code: "1261"},
      %ReqLLM.Error.API.Request{reason: "prompt is too long: 9 tokens > 8", status: 400}
    ]

    for rejected <- rejections do
      next = fn %{messages: messages} = called ->
        send(test, {:called, messages})
        if messages == history, do: {:error, rejected}, else: {:ok, called}
      end

      assert {:ok, %{messages: [_summary | _kept]}} = Compaction.call(context, next, [])
      assert_received {:called, ^history}
      assert_received {:called, [%{content: [%{text: "A summary of" <> _rest}]} | _kept]}

      always = fn _called -> {:error, rejected} end
      assert {:error, ^rejected} = Compaction.call(context, always, [])
    end
  end

  test "passes on an error it can't fix by summarising" do
    reject(&ReqLLM.stream_text/3)
    broken = %ReqLLM.Error.API.Request{reason: "Bad request", status: 400}
    long = %{broken | kind: :context_length_exceeded}

    history = build_history()
    context = build_context(history)
    assert {:error, ^broken} = Compaction.call(context, fn _called -> {:error, broken} end, [])

    hi = ReqLLM.Context.user("Hi.")
    context = build_context([hi])
    assert {:error, ^long} = Compaction.call(context, fn _called -> {:error, long} end, [])
  end

  test "leaves the history as it was when the summary fails" do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:error, :timeout} end)
    history = build_history()
    context = build_context(history)
    assert {:ok, %{messages: ^history}} = run(context, window: 200)
    refute_received {:compacted, _metadata}
  end

  test "reads the window from the model catalog where it isn't given" do
    reject(&ReqLLM.stream_text/3)
    history = build_history()
    context = build_context(history)
    assert {:ok, %{messages: ^history}} = run(context, [])
  end

  test "counts a catalog window above 200,000 tokens as 200,000" do
    test = self()
    last = %{answer("d") | usage: %{input_tokens: 190_000, output_tokens: 20}}

    expect(ReqLLM, :stream_text, fn _model, _messages, _opts ->
      send(test, :summarising)
      {:ok, answer("They talked.")}
    end)

    history = build_history()
    context = build_context(history, model: "openai:gpt-5", response: last)

    assert {:ok, %{messages: [_summary | _kept]}} = run(context, [])
    assert_received :summarising
  end

  test "is on unless a definition turns it off, with the defaults a definition doesn't override",
       context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    name = :"wardrik #{context.test}"

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, name},
        name: name,
        store: store,
        defaults: %{"compaction" => %{"at" => 0.3}}
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    base = %{"model" => "anthropic:claude-haiku-4-5"}

    assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/a", base)
    assert {Compaction, [at: 0.3]} in opts[:middleware]

    tuned = Map.put(base, "compaction", %{"at" => 0.5, "keep" => 0.2, "window" => 1000})
    assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/a", tuned)
    assert {Compaction, [at: 0.5, keep: 0.2, window: 1000]} in opts[:middleware]

    cheaper = %{
      "model" => "openai:gpt-5-mini",
      "model_options" => %{"reasoning_effort" => "low", "receive_timeout" => 60}
    }

    routed = Map.put(base, "compaction", cheaper)
    assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/a", routed)
    assert {Compaction, settings} = List.keyfind(opts[:middleware], Compaction, 0)
    assert settings[:model] == "openai:gpt-5-mini"

    assert Enum.sort(settings[:model_options]) == [
             reasoning_effort: :low,
             receive_timeout: 60_000
           ]

    unknown = Map.put(base, "compaction", %{"model" => "nowhere:small"})
    assert {:error, error} = Wardrik.Resolution.resolve(wardrik, "acme/a", unknown)
    assert Exception.message(error) =~ "there's no provider nowhere"

    off = Map.put(base, "compaction", false)
    assert {:ok, opts} = Wardrik.Resolution.resolve(wardrik, "acme/a", off)

    refute Enum.any?(opts[:middleware], &match?({Compaction, _opts}, &1))
  end
end
