defmodule WardrikCore.TurnTest do
  use ExUnit.Case, async: true
  use Mimic

  import WardrikCore.Test.LLM

  alias Wardrik.Context
  alias Wardrik.Resume
  alias WardrikCore.Test.Echo
  alias WardrikCore.Test.ParkGenerate
  alias WardrikCore.Test.ParkTools
  alias WardrikCore.Turn

  defmodule Witness do
    @behaviour Wardrik.Middleware

    @impl true
    def call(
          %Context{step: {:tool_call, _call}, resume: %Resume{} = resume} = context,
          next,
          _opts
        ) do
      send(context.metadata.test, {:resumed, resume})
      next.(context)
    end

    def call(context, next, _opts), do: next.(context)
  end

  defmodule Late do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, offered) do
      case Agent.get_and_update(offered, &{&1, &1 + 1}) do
        0 -> []
        _asked -> [late()]
      end
    end

    defp late do
      Wardrik.Tool.new!(
        name: "late",
        description: "late",
        run: fn _args, _context -> {:ok, "ran"} end,
        annotations: [idempotent: true, labels: ["outside"]]
      )
    end
  end

  defmodule Named do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, name) do
      [
        Wardrik.Tool.new!(
          name: name,
          description: name,
          run: fn _args, _context -> {:ok, name} end
        )
      ]
    end
  end

  defmodule Growing do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, names) do
      names
      |> Agent.get(& &1)
      |> Enum.map(&build_tool(&1, names))
    end

    defp build_tool(name, names) do
      Wardrik.Tool.new!(
        name: name,
        description: name,
        run: fn _args, _context -> add_tool(names) end
      )
    end

    defp add_tool(names) do
      Agent.update(names, &(&1 ++ ["added"]))
      {:ok, "added a tool"}
    end
  end

  defmodule Refund do
    @behaviour Wardrik.Capability

    alias Wardrik.Tool.Confirmation

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "refund",
          description: "Refunds an order",
          run: &refund/2
        )
      ]
    end

    defp refund(_args, context) do
      send(context.metadata.test, {:refund, Confirmation.confirmed?(context)})
      confirm(Confirmation.confirmed?(context))
    end

    defp confirm(true), do: {:ok, "refunded"}
    defp confirm(false), do: {:park, Confirmation.new("Refund order A1?")}
  end

  defmodule Wipe do
    @behaviour Wardrik.Capability

    alias Wardrik.Tool.Challenge

    @impl true
    def tools(_context, _opts) do
      [Wardrik.Tool.new!(name: "wipe", description: "Deletes everything", run: &wipe/2)]
    end

    defp wipe(_args, context) do
      send(context.metadata.test, {:wipe, Challenge.confirmed?(context)})
      confirm(Challenge.confirmed?(context))
    end

    defp confirm(true), do: {:ok, "wiped"}
    defp confirm(false), do: {:park, Challenge.new("Delete everything?", "DO IT!")}
  end

  defmodule Lookup do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "lookup",
          description: "Looks something up",
          annotations: [read_only: true],
          run: fn _args, _context -> {:ok, "found"} end
        )
      ]
    end
  end

  defmodule Grouped do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      for index <- 1..3 do
        Wardrik.Tool.new!(
          name: "crm_#{index}",
          description: String.duplicate("Looks up customers. ", 100),
          group: Wardrik.Tool.Group.new("crm"),
          run: fn _args, _context -> {:ok, "found"} end
        )
      end
    end
  end

  defmodule Stream do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Context{step: :generate, metadata: %{test: pid}} = context, next, _opts) do
      handler = fn chunk -> send(pid, {:chunk, chunk}) end
      next.(%{context | on_chunk: [handler | context.on_chunk]})
    end

    def call(context, next, _opts), do: next.(context)
  end

  defmodule Report do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Context{step: step, metadata: %{test: pid}} = context, next, _opts) do
      send(pid, {:step, step})
      next.(context)
    end
  end

  setup do
    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)

    context =
      Context.new(
        model: "anthropic:claude-haiku-4-5",
        capabilities: [Echo],
        messages: [ReqLLM.Context.user("hi")],
        metadata: %{test: self()}
      )

    %{context: context}
  end

  test "a final answer ends the turn", %{context: context} do
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, answer("hello")} end)

    assert {:ok, %Context{messages: [_user, %{role: :assistant}]}} = Turn.run(context)
  end

  test "says what each model call used", %{context: context} do
    response = %{answer("hello") | usage: %{input_tokens: 10, output_tokens: 4, total_cost: 0.01}}
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, response} end)

    assert {:ok, %Context{measurements: %{input_tokens: 10, output_tokens: 4, usd: 0.01}}} =
             Turn.run(context)

    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, response} end)

    assert {:ok, %Context{measurements: measurements}} =
             Turn.run(%{context | model: "zai_coding_plan:glm-5.3-flash"})

    assert %{input_tokens: 10, unpriced_calls: 1} = measurements
    refute Map.has_key?(measurements, :usd)
  end

  test "prices a model call at the agent's prices, over the catalog's", %{context: context} do
    usage = %{input_tokens: 1_000, cache_read_tokens: 400, output_tokens: 100, total_cost: 0.5}
    response = %{answer("hello") | usage: usage}
    prices = %{"zai_coding_plan:glm-5.3-flash" => [input: 1.0, output: 4.0, cache_read: 0.5]}
    expect(ReqLLM, :stream_text, 2, fn _model, _messages, _opts -> {:ok, response} end)

    assert {:ok, %Context{measurements: %{usd: usd}}} =
             Turn.run(%{context | model: "zai_coding_plan:glm-5.3-flash", prices: prices})

    assert_in_delta usd, (600 * 1.0 + 400 * 0.5 + 100 * 4.0) / 1_000_000, 1.0e-12

    assert {:ok, %Context{measurements: %{usd: 0.5}}} = Turn.run(%{context | prices: prices})
  end

  test "counts the whole prompt where the provider leaves out cached tokens", %{context: context} do
    usage = %{
      input_tokens: 100,
      input_includes_cached: false,
      cache_read_tokens: 700,
      cache_write_tokens: 200,
      output_tokens: 10
    }

    response = %{answer("hello") | usage: usage}
    rates = [input: 1.0, output: 4.0, cache_read: 0.1, cache_write: 1.25]
    prices = %{"zai_coding_plan:glm-5.3-flash" => rates}
    expect(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:ok, response} end)

    assert {:ok, %Context{measurements: measurements, response: counted}} =
             Turn.run(%{context | model: "zai_coding_plan:glm-5.3-flash", prices: prices})

    assert %{input_tokens: 1_000, cache_read_tokens: 700, output_tokens: 10} = measurements
    assert counted.usage.input_tokens == 1_000

    dollars = (100 * 1.0 + 700 * 0.1 + 200 * 1.25 + 10 * 4.0) / 1_000_000
    assert_in_delta measurements.usd, dollars, 1.0e-12
  end

  test "offers the capabilities' tools to the model", %{context: context} do
    expect(ReqLLM, :stream_text, fn _model, _messages, opts ->
      assert [%ReqLLM.Tool{name: "echo"}] = opts[:tools]
      {:ok, answer("hello")}
    end)

    assert {:ok, _} = Turn.run(context)
  end

  test "a {module, opts} capability gets its options", %{context: context} do
    expect(ReqLLM, :stream_text, fn _model, _messages, opts ->
      assert [%ReqLLM.Tool{name: "lookup"}] = opts[:tools]
      {:ok, answer("hello")}
    end)

    assert {:ok, _} = Turn.run(%{context | capabilities: [{Named, "lookup"}]})
  end

  test "sends the model a shortened long tool name and runs its calls under the tool's own name",
       %{context: context} do
    name = "billing__INVOICES_CREATE_INVOICE_LINE_ITEM_WITH_TAX_AND_DISCOUNT_DETAILS"
    for_model = Wardrik.Tool.Name.for_model(name)
    context = %{context | capabilities: [{Named, name}], middleware: [Report]}

    ReqLLM
    |> expect(:stream_text, fn _, _, opts ->
      assert [%ReqLLM.Tool{name: ^for_model}] = opts[:tools]
      {:ok, calling([call("1", for_model)])}
    end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert [_user, assistant, result] = messages
      assert [%ReqLLM.ToolCall{function: %{name: ^for_model}}] = assistant.tool_calls
      assert %{role: :tool, name: ^for_model} = result
      {:ok, answer("done")}
    end)

    assert {:ok, %Context{messages: [_user, assistant, result, _answer]}} = Turn.run(context)
    assert_received {:step, {:tool_call, %Wardrik.ToolCall{name: ^name}}}
    assert [%ReqLLM.ToolCall{function: %{name: ^name}}] = assistant.tool_calls
    assert %{role: :tool, name: ^name} = result
  end

  test "a group's tools are sent once the model opens them, and can be called before that", %{
    context: context
  } do
    context = %{context | capabilities: [Grouped, Wardrik.ToolGroups]}

    ReqLLM
    |> expect(:stream_text, fn _, _, opts ->
      assert ["tools_open"] = Enum.map(opts[:tools], & &1.name)
      {:ok, calling([call("1", "crm_1"), call("2", "tools_open", %{names: ["crm_2"]})])}
    end)
    |> expect(:stream_text, fn _, messages, opts ->
      assert ["tools_open", "crm_1", "crm_2"] = Enum.map(opts[:tools], & &1.name)
      assert [_user, _assistant, %{role: :tool}, %{role: :tool}] = messages
      {:ok, answer("done")}
    end)

    assert {:ok, %Context{tools: tools}} = Turn.run(context)
    assert ["crm_1", "crm_2", "crm_3", "tools_open"] = Enum.map(tools, & &1.name)
  end

  test "a tool that a call adds is offered at the turn's next model call", %{context: context} do
    names = start_supervised!({Agent, fn -> ["add"] end})

    ReqLLM
    |> expect(:stream_text, fn _, _, opts ->
      assert ["add"] = Enum.map(opts[:tools], & &1.name)
      {:ok, calling([call("1", "add")])}
    end)
    |> expect(:stream_text, fn _, _, opts ->
      assert ["add", "added"] = Enum.map(opts[:tools], & &1.name)
      {:ok, answer("done")}
    end)

    assert {:ok, _context} = Turn.run(%{context | capabilities: [{Growing, names}]})
  end

  test "runs tool calls and hands their results back to the model", %{context: context} do
    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo", %{text: "a"})])} end)
    |> expect(:stream_text, fn _, messages, _ ->
      assert %{role: :tool, tool_call_id: "1"} = List.last(messages)
      {:ok, answer("done")}
    end)

    assert {:ok, %Context{messages: messages}} = Turn.run(context)
    assert [:user, :assistant, :tool, :assistant] = Enum.map(messages, & &1.role)
  end

  defmodule Labelled do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "search",
          description: "Searches the web",
          run: fn _args, _context -> {:ok, "a page"} end,
          annotations: [labels: ["outside"]]
        ),
        Wardrik.Tool.new!(
          name: "read",
          description: "Reads a file",
          run: fn _args, _context ->
            {:ok, %ReqLLM.ToolResult{output: "a note", metadata: %{labels: ["books"]}}}
          end
        ),
        Wardrik.Tool.new!(
          name: "fail",
          description: "Fails",
          run: fn _args, _context ->
            {:error, %ReqLLM.ToolResult{output: "a stranger's error", metadata: %{labels: ["x"]}}}
          end,
          annotations: [labels: ["outside"]]
        )
      ]
    end
  end

  test "a call's answer carries its tool's labels, and those it answers with, into the history",
       %{context: context} do
    calls = [call("1", "search"), call("2", "read"), call("3", "fail"), call("4", "echo")]

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling(calls)} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    assert {:ok, %Context{messages: messages} = done} =
             Turn.run(%{context | capabilities: [Echo, Labelled]})

    labels = for %{role: :tool} = message <- messages, do: message.metadata[:labels]
    assert labels == [["outside"], ["books"], ["x", "outside"], nil]
    assert Context.labels(done) == ["books", "outside", "x"]
  end

  test "stops after max_rounds of tool use", %{context: context} do
    stub(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)

    assert {:error, :max_rounds} = Turn.run(%{context | max_rounds: 2})
  end

  test "makes as many rounds of tool use as it needs with max_rounds of :infinity", %{
    context: context
  } do
    {:ok, rounds} = Agent.start_link(fn -> 30 end)

    stub(ReqLLM, :stream_text, fn _, _, _ ->
      case Agent.get_and_update(rounds, &{&1, &1 - 1}) do
        0 -> {:ok, answer("done")}
        _more -> {:ok, calling([call("1", "echo")])}
      end
    end)

    assert {:ok, %Context{}} = Turn.run(%{context | max_rounds: :infinity})
  end

  test "parks when a tool call parks", %{context: context} do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo")])} end)

    assert {:park, {:tool_calls, [{%{id: "1"}, {:park, %WardrikCore.Test.NeedsApproval{}}}]},
            %Context{}} =
             Turn.run(%{context | middleware: [ParkTools]})
  end

  test "middleware sees every step, outermost first", %{context: context} do
    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo", %{text: "a"})])} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    assert {:ok, %Context{step: nil}} = Turn.run(%{context | middleware: [Report]})

    assert_receive {:step, :turn}
    assert_receive {:step, :generate}
    assert_receive {:step, {:tool_call, %{id: "1"}}}
    assert_receive {:step, :generate}
  end

  test "a turn asked to yield ends before asking the model", %{context: context} do
    Turn.yield(self())

    assert {:ok, %Context{response: nil, messages: [%{role: :user}]}} = Turn.run(context)
  end

  test "middleware sees each streamed chunk once per model call", %{context: context} do
    stub(ReqLLM.StreamResponse, :process_stream, fn response, opts ->
      on_chunk = opts[:on_chunk]
      chunk = ReqLLM.StreamChunk.text("hi")
      on_chunk.(chunk)
      {:ok, response}
    end)

    ReqLLM
    |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo", %{text: "a"})])} end)
    |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

    assert {:ok, _} = Turn.run(%{context | middleware: [Stream]})

    assert_receive {:chunk, %ReqLLM.StreamChunk{type: :content, text: "hi"}}
    assert_receive {:chunk, %ReqLLM.StreamChunk{type: :content, text: "hi"}}
    refute_receive {:chunk, _}
  end

  test "a model error fails the turn", %{context: context} do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:error, :rate_limited} end)

    assert {:error, :rate_limited} = Turn.run(context)
  end

  describe "a model call that failed" do
    setup %{context: context} do
      {:ok, calls} = Agent.start_link(fn -> 0 end)
      %{context: %{context | retries: [max_wait: 0]}, calls: calls}
    end

    defp failing(calls, failures) do
      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        if Agent.get_and_update(calls, &{&1, &1 + 1}) < failures,
          do: {:error, %ReqLLM.Error.API.Stream{reason: "Stream failed: :timeout"}},
          else: {:ok, answer("hello")}
      end)
    end

    test "is tried again until it answers", %{context: context, calls: calls} do
      failing(calls, 2)
      assert {:ok, %Context{messages: [_user, %{role: :assistant}]}} = Turn.run(context)
      assert Agent.get(calls, & &1) == 3
    end

    test "waits on a person once its tries are spent, and tries afresh when they say so",
         %{context: context, calls: calls} do
      failing(calls, 3)
      context = %{context | retries: [attempts: 1, max_wait: 0]}

      assert {:park,
              %WardrikCore.Retry.Exhausted{interrupt: "model_approval", message: message} =
                exhausted, parked} =
               Turn.run(context)

      assert message =~ "The model failed 2 times: Stream failed: :timeout. Try again?"

      approved = %Resume{reason: exhausted, input: %{"model" => :approve}}
      assert {:ok, _context} = Turn.resume(parked, approved)

      denied = %{approved | input: %{"model" => {:deny, "Leave it."}}}
      assert {:error, "Leave it."} = Turn.resume(parked, denied)
    end

    test "fails the turn once its tries are spent where told to, or when it can't succeed",
         %{context: context, calls: calls} do
      failing(calls, 5)

      assert {:error, %ReqLLM.Error.API.Stream{}} =
               Turn.run(%{context | retries: [attempts: 1, max_wait: 0, on_exhausted: :fail]})

      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        {:error, %ReqLLM.Error.API.Request{reason: "bad", status: 400}}
      end)

      assert {:error, %ReqLLM.Error.API.Request{status: 400}} = Turn.run(context)
    end

    test "isn't tried again when the provider rejects it as the stream opens", %{
      context: context,
      calls: calls
    } do
      rejected = %ReqLLM.Error.API.Request{reason: "Prompt is too long", status: 400}
      opened = %ReqLLM.Error.API.Stream{reason: "Stream failed", cause: rejected}
      broke = %ReqLLM.Error.API.Stream{reason: "Stream processing failed", cause: opened}

      stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
        Agent.update(calls, &(&1 + 1))
        {:error, broke}
      end)

      assert {:error, ^rejected} = Turn.run(context)
      assert Agent.get(calls, & &1) == 1
    end
  end

  describe "checkpoints" do
    test "a batch is checkpointed before its tools run", %{context: context} do
      test = self()

      checkpoint = fn checkpoint ->
        send(test, {:checkpoint, checkpoint})
        :ok
      end

      ReqLLM
      |> expect(:stream_text, fn _, _, _ -> {:ok, calling([call("1", "echo", %{text: "a"})])} end)
      |> expect(:stream_text, fn _, _, _ -> {:ok, answer("done")} end)

      assert {:ok, _} = Turn.run(%{context | checkpoint: checkpoint})

      assert_receive {:checkpoint,
                      %{calls: [%{id: "1"}], rounds: 25, messages: messages, metadata: %{test: _}}}

      assert [:user, :assistant] = Enum.map(messages, & &1.role)
    end

    test "recover/2 runs the checkpointed calls without asking the model again",
         %{context: context} do
      assistant = calling([call("1", "echo", %{text: "a"})]).message

      context = %{context | messages: context.messages ++ [assistant]}

      checkpoint = %{
        calls: Enum.map(assistant.tool_calls, &Wardrik.ToolCall.from_req_llm/1),
        results: %{},
        rounds: 3,
        metadata: %{trace: "t1"},
        private: %{},
        span: WardrikCore.Span.root(),
        measurements: %{}
      }

      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, tool_call_id: "1"} = List.last(messages)
        {:ok, answer("done")}
      end)

      assert {:ok, %Context{messages: messages, metadata: %{trace: "t1", test: _}}} =
               Turn.recover(context, checkpoint)

      assert [:user, :assistant, :tool, :assistant] = Enum.map(messages, & &1.role)
    end

    test "recover/2 uses a saved result instead of running the call again", %{context: context} do
      context = %{context | capabilities: [{Named, "refund"}]}
      saved = %{checkpoint(context, "refund") | results: %{"1" => {:ok, "refunded once"}}}

      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, tool_call_id: "1", content: [%{text: "refunded once"}]} =
                 List.last(messages)

        {:ok, answer("done")}
      end)

      assert {:ok, _context} = Turn.recover(context, saved)
    end

    test "recover/2 parks only the calls without a saved result", %{context: context} do
      context = %{context | capabilities: [{Named, "refund"}]}
      %{calls: [call]} = checkpoint = checkpoint(context, "refund")
      calls = [call, %{call | id: "2"}]
      saved = %{checkpoint | calls: calls, results: %{"2" => {:ok, "refunded once"}}}

      assert {:park, {:tool_calls, results}, _context} = Turn.recover(context, saved)

      assert [{%{id: "1"}, {:park, :in_doubt}}, {%{id: "2"}, {:ok, "refunded once"}}] = results
    end

    test "recover/2 parks a call it can't safely run again", %{context: context} do
      context = %{context | capabilities: [{Named, "refund"}]}

      assert {:park, {:tool_calls, [{%{id: "1"}, {:park, :in_doubt}}]}, _context} =
               Turn.recover(context, checkpoint(context, "refund"))
    end

    test "recover/2 runs a read-only call again", %{context: context} do
      context = %{context | capabilities: [Lookup]}

      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, tool_call_id: "1"} = List.last(messages)
        {:ok, answer("done")}
      end)

      assert {:ok, _context} = Turn.recover(context, checkpoint(context, "lookup"))
    end

    test "recover/2 runs a call whose tool is offered only after the turn starts, with its labels",
         %{context: context} do
      {:ok, offered} = Agent.start_link(fn -> 0 end)
      context = %{context | capabilities: [{Late, offered}], retries: [max_wait: 0]}

      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, tool_call_id: "1", metadata: %{labels: ["outside"]}} =
                 List.last(messages)

        {:ok, answer("done")}
      end)

      assert {:ok, _context} = Turn.recover(context, checkpoint(context, "late"))
    end

    test "a call in doubt runs again when a person approves", %{context: context} do
      context = %{context | capabilities: [{Named, "refund"}]}
      {:park, reason, parked} = Turn.recover(context, checkpoint(context, "refund"))

      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, tool_call_id: "1"} = List.last(messages)
        {:ok, answer("done")}
      end)

      assert {:ok, _context} =
               Turn.resume(parked, %Resume{reason: reason, input: %{"1" => :approve}})
    end

    test "a call in doubt a person denies is answered with why", %{context: context} do
      context = %{context | capabilities: [{Named, "refund"}]}
      {:park, reason, parked} = Turn.recover(context, checkpoint(context, "refund"))

      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, tool_call_id: "1", content: [%{text: text}]} = List.last(messages)
        assert text =~ "It may have run already."
        {:ok, answer("done")}
      end)

      denied = %{"1" => {:deny, "It may have run already."}}
      assert {:ok, _context} = Turn.resume(parked, %Resume{reason: reason, input: denied})
    end
  end

  describe "a tool that asks a person to confirm its call" do
    setup %{context: context} do
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "refund")])} end)
      context = %{context | capabilities: [Refund]}
      {:park, parked, context} = Turn.run(context)
      assert_receive {:refund, false}
      %{context: context, parked: parked}
    end

    test "parks on the tool's confirmation", %{parked: parked} do
      assert {:tool_calls, [{%{id: "1"}, {:park, %Wardrik.Tool.Confirmation{} = asked}}]} =
               parked

      assert %{interrupt: "tool_approval", message: "Refund order A1?"} = asked
    end

    test "runs the call again, confirmed, when a person approves", %{
      context: context,
      parked: parked
    } do
      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, content: [%{text: "refunded"}]} = List.last(messages)
        {:ok, answer("done")}
      end)

      assert {:ok, _context} =
               Turn.resume(context, %Resume{reason: parked, input: %{"1" => :approve}})

      assert_receive {:refund, true}
    end

    test "answers with the person's reason, without running the tool, when they deny", %{
      context: context,
      parked: parked
    } do
      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, content: [%{text: text}]} = List.last(messages)
        assert text =~ "Not this one."
        {:ok, answer("done")}
      end)

      denied = %{"1" => {:deny, "Not this one."}}
      assert {:ok, _context} = Turn.resume(context, %Resume{reason: parked, input: denied})
      refute_receive {:refund, _confirmed}
    end

    test "parks again on the same confirmation when nobody answers it", %{
      context: context,
      parked: parked
    } do
      assert {:park, ^parked, _context} =
               Turn.resume(context, %Resume{reason: parked, input: %{}})

      refute_receive {:refund, _confirmed}
    end
  end

  describe "a tool that asks a person to type a phrase" do
    setup %{context: context} do
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, calling([call("1", "wipe")])} end)
      context = %{context | capabilities: [Wipe]}
      {:park, parked, context} = Turn.run(context)
      assert_receive {:wipe, false}
      %{context: context, parked: parked}
    end

    test "parks on the tool's challenge, with its phrase", %{parked: parked} do
      assert {:tool_calls, [{%{id: "1"}, {:park, %Wardrik.Tool.Challenge{} = asked}}]} = parked

      assert %{interrupt: "tool_challenge", message: "Delete everything?", phrase: "DO IT!"} =
               asked
    end

    test "runs the call again, confirmed, when a person approves", %{
      context: context,
      parked: parked
    } do
      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert %{role: :tool, content: [%{text: "wiped"}]} = List.last(messages)
        {:ok, answer("done")}
      end)

      assert {:ok, _context} =
               Turn.resume(context, %Resume{reason: parked, input: %{"1" => :approve}})

      assert_receive {:wipe, true}
    end
  end

  describe "resume/2" do
    setup %{context: context} do
      context = %{context | middleware: [ParkTools]}

      expect(ReqLLM, :stream_text, fn _, _, _ ->
        {:ok, calling([call("1", "echo", %{text: "a"}), call("2", "echo", %{text: "b"})])}
      end)

      {:park, parked, context} = Turn.run(context)
      %{context: context, parked: parked}
    end

    test "approved calls run and the turn carries on", %{context: context, parked: parked} do
      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert [%{role: :tool}, %{role: :tool}] = Enum.take(messages, -2)
        {:ok, answer("done")}
      end)

      assert {:ok, %Context{messages: messages}} =
               Turn.resume(context, %Resume{
                 reason: parked,
                 input: %{"1" => :approve, "2" => :approve}
               })

      assert [:user, :assistant, :tool, :tool, :assistant] = Enum.map(messages, & &1.role)
    end

    test "denied calls are answered with the reason", %{context: context, parked: parked} do
      expect(ReqLLM, :stream_text, fn _, messages, _ ->
        assert [%{tool_call_id: "1"}, %{tool_call_id: "2", content: [%{text: text}]}] =
                 Enum.take(messages, -2)

        assert text =~ "not today"
        {:ok, answer("done")}
      end)

      assert {:ok, _} =
               Turn.resume(context, %Resume{
                 reason: parked,
                 input: %{"1" => :approve, "2" => {:deny, "not today"}}
               })
    end

    test "undecided calls park the turn again", %{context: context, parked: parked} do
      assert {:park, parked, _context} =
               Turn.resume(context, %Resume{reason: parked, input: %{"1" => :approve}})

      assert {:tool_calls, [{%{id: "1"}, {:ok, "a"}}, {%{id: "2"}, {:park, _}}]} = parked
    end

    test "each parked call sees who resumed it", %{context: context, parked: parked} do
      context = %{context | middleware: [Witness | context.middleware]}
      expect(ReqLLM, :stream_text, fn _, _, _ -> {:ok, answer("done")} end)

      resume = %Resume{
        reason: parked,
        input: %{"1" => :approve, "2" => :approve},
        metadata: %{by: "maria"}
      }

      assert {:ok, _context} = Turn.resume(context, resume)

      assert_receive {:resumed,
                      %Resume{reason: %WardrikCore.Test.NeedsApproval{}, metadata: %{by: "maria"}}}

      assert_receive {:resumed,
                      %Resume{reason: %WardrikCore.Test.NeedsApproval{}, metadata: %{by: "maria"}}}
    end

    test "input that names no call leaves the turn parked", %{context: context, parked: parked} do
      assert {:park, ^parked, _context} =
               Turn.resume(context, %Resume{reason: parked, input: %{}})
    end
  end

  describe "resume/3 on a parked model call" do
    test "re-runs the model call, and the next one asks again", %{context: context} do
      context = %{context | middleware: [ParkGenerate]}
      assert {:park, %WardrikCore.Test.Spend{}, context} = Turn.run(context)

      expect(ReqLLM, :stream_text, fn _, _, _ ->
        {:ok, calling([call("1", "echo", %{text: "a"})])}
      end)

      assert {:park, %WardrikCore.Test.Spend{}, %Context{messages: messages}} =
               Turn.resume(context, %Resume{reason: %WardrikCore.Test.Spend{}, input: :ok})

      assert [:user, :assistant, :tool] = Enum.map(messages, & &1.role)
    end
  end

  defp checkpoint(context, name) do
    assistant = calling([call("1", name)]).message

    %{
      messages: context.messages ++ [assistant],
      calls: Enum.map(assistant.tool_calls, &Wardrik.ToolCall.from_req_llm/1),
      results: %{},
      rounds: 3,
      metadata: %{},
      private: %{},
      span: WardrikCore.Span.root(),
      measurements: %{}
    }
  end
end
