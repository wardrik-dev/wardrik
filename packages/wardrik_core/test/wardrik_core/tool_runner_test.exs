defmodule WardrikCore.ToolRunnerTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.ToolCall
  alias WardrikCore.ToolRunner

  @moduletag :capture_log

  defmodule Deny do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Context{step: {:tool_call, call}} = context, next, _opts) do
      if call.name == "echo", do: {:error, "not allowed"}, else: next.(context)
    end
  end

  defmodule Park do
    @behaviour Wardrik.Middleware

    @impl true
    def call(context, _next, _opts), do: {:park, %WardrikCore.Test.NeedsApproval{}, context}
  end

  defmodule Report do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Context{step: step, metadata: %{test: pid}} = context, next, _opts) do
      send(pid, {:step, step, self()})
      next.(context)
    end
  end

  defmodule Later do
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, offered: offered) do
      case Agent.get_and_update(offered, &{&1, &1 + 1}) do
        0 -> []
        _asked -> [later()]
      end
    end

    defp later do
      Wardrik.Tool.new!(
        name: "later",
        description: "later",
        schema: [],
        run: fn _args, %Context{step: {:tool_call, call}} -> {:ok, call.id} end,
        annotations: [idempotent: true]
      )
    end
  end

  setup do
    tools = [
      tool("echo", fn %{text: text}, _context -> {:ok, text} end),
      tool("whoami", fn _args, %Context{step: {:tool_call, call}} -> {:ok, call.id} end),
      tool("die", fn _args, _context -> exit(:boom) end),
      tool("raise", fn _args, _context -> raise "kaput" end),
      tool("hang", fn _args, _context -> receive do: (:never -> :ok) end),
      tool("slow", fn _args, _context -> receive do: (:never -> :ok) end,
        annotations: [timeout: 50]
      )
    ]

    context =
      Context.new(
        tools: tools,
        metadata: %{test: self()}
      )

    %{context: context}
  end

  test "answers each call in order", %{context: context} do
    calls = [call("1", "echo", %{text: "a"}), call("2", "echo", %{text: "b"})]

    assert [{%{id: "1"}, {:ok, "a"}}, {%{id: "2"}, {:ok, "b"}}] = run(context, calls)
  end

  test "a tool that exits or hangs is answered with an error", %{context: context} do
    calls = [call("1", "die"), call("2", "hang"), call("3", "echo", %{text: "ok"})]

    assert [
             {_, {:error, {:exit, :boom}}},
             {_, {:error, {:exit, :timeout}}},
             {_, {:ok, "ok"}}
           ] = run(context, calls, timeout: 100)
  end

  describe "retries" do
    setup %{context: context} do
      test = self()
      id = "retries-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        id,
        [:wardrik_core, :tool_call, :retrying],
        fn _event, _measurements, metadata, _config -> send(test, {:retrying, metadata}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)
      {:ok, tries} = Agent.start_link(fn -> 0 end)
      %{context: %{context | agent_id: id, retries: [max_wait: 0]}, tries: tries}
    end

    defp flaky(tries, fail, annotations) do
      tool(
        "flaky",
        fn _args, _context ->
          tried = Agent.get_and_update(tries, &{&1, &1 + 1})
          if tried < 2, do: fail.(), else: {:ok, "done"}
        end,
        annotations: annotations
      )
    end

    defp with_tool(context, tool), do: %{context | tools: [tool | context.tools]}

    test "runs a repeatable call that crashed, raised or ran out of time again until it answers",
         %{context: context, tries: tries} do
      raising = flaky(tries, fn -> raise "blip" end, idempotent: true)
      assert [{_, {:ok, "done"}}] = run(with_tool(context, raising), [call("1", "flaky")])
      assert_receive {:retrying, %{call: %{id: "1"}, attempt: 1, reason: %RuntimeError{}}}
      assert_receive {:retrying, %{attempt: 2, attempts: 6, wait_ms: 0}}

      Agent.update(tries, fn _tried -> 0 end)
      hanging = flaky(tries, fn -> receive do: (:never -> :ok) end, read_only: true, timeout: 20)
      assert [{_, {:ok, "done"}}] = run(with_tool(context, hanging), [call("2", "flaky")])
      assert_receive {:retrying, %{call: %{id: "2"}, reason: {:exit, :timeout}}}
    end

    test "answers what a tool said went wrong, and never repeats a call that may have changed something",
         %{context: context, tries: tries} do
      answering = flaky(tries, fn -> {:error, "No such order."} end, idempotent: true)

      assert [{_, {:error, "No such order."}}] =
               run(with_tool(context, answering), [call("1", "flaky")])

      Agent.update(tries, fn _tried -> 0 end)
      changing = flaky(tries, fn -> raise "blip" end, [])

      assert [{_, {:error, %RuntimeError{message: "blip"}}}] =
               run(with_tool(context, changing), [call("2", "flaky")])

      refute_received {:retrying, _metadata}
    end

    test "runs any call again whose tool raised that it didn't run",
         %{context: context, tries: tries} do
      unavailable = fn -> raise Wardrik.Tool.UnavailableError, "No worker is connected." end
      waiting = flaky(tries, unavailable, [])

      assert [{_, {:ok, "done"}}] = run(with_tool(context, waiting), [call("1", "flaky")])
      assert_receive {:retrying, %{call: %{id: "1"}, attempt: 1}}
      assert Agent.get(tries, & &1) == 3
    end

    test "runs a resumed call once its tool is offered again", %{context: context} do
      {:ok, offered} = Agent.start_link(fn -> 0 end)
      context = %{context | capabilities: [{Later, offered: offered}]}
      resume = %{"1" => %Wardrik.Resume{reason: :in_doubt, input: %{}}}

      assert [{_, {:ok, "1"}}] = run(context, [call("1", "later")], resume: resume)
      assert_receive {:retrying, %{call: %{id: "1"}, reason: %Wardrik.Tool.UnavailableError{}}}
    end

    test "reports a resumed call before its tool runs, and says if it's safe to repeat", %{
      context: context
    } do
      test = self()

      report = fn progress ->
        send(test, progress)
        :ok
      end

      tool = fn name, annotations ->
        Wardrik.Tool.new!(
          name: name,
          description: name,
          run: fn _args, %{step: {:tool_call, call}} ->
            send(test, {:ran, call.id, name})
            {:ok, "done"}
          end,
          annotations: annotations
        )
      end

      tools = [tool.("pay", []), tool.("look", read_only: true)]
      context = %{context | tools: tools, on_call: report}
      calls = [call("1", "pay"), call("2", "look"), call("3", "pay")]
      resume = Map.new(["1", "2"], &{&1, %Wardrik.Resume{reason: :signed_in, input: %{}}})

      assert [{_, {:ok, _}}, {_, {:ok, _}}, {_, {:ok, _}}] = run(context, calls, resume: resume)
      {:messages, messages} = Process.info(test, :messages)

      for {id, name, recovery} <- [{"1", "pay", :ask}, {"2", "look", :repeat}] do
        reported = Enum.find_index(messages, &(&1 == {:resumed, id, recovery}))
        ran = Enum.find_index(messages, &(&1 == {:ran, id, name}))
        assert reported < ran
      end

      refute_received {:resumed, "3", _recovery}
    end

    test "answers a resumed call whose tool is never offered", %{context: context} do
      context = %{context | retries: [attempts: 1, max_wait: 0]}
      resume = %{"1" => %Wardrik.Resume{reason: :in_doubt, input: %{}}}

      assert [{_, {:error, %Wardrik.Tool.UnavailableError{message: message}}}] =
               run(context, [call("1", "gone")], resume: resume)

      assert message == "gone isn't offered now, so it didn't run."
    end

    test "answers a call to a tool nobody offers at once", %{context: context} do
      assert [{_, {:error, "Unknown tool: invented"}}] = run(context, [call("1", "invented")])
      refute_received {:retrying, _metadata}
    end

    test "answers with the last failure once the tries are spent", %{
      context: context,
      tries: tries
    } do
      raising = flaky(tries, fn -> raise "blip" end, idempotent: true)
      context = %{with_tool(context, raising) | retries: [attempts: 1, max_wait: 0]}
      assert [{_, {:error, %RuntimeError{message: "blip"}}}] = run(context, [call("1", "flaky")])
    end
  end

  test "a JSON Schema tool's arguments are validated", %{context: context} do
    schema = %{
      "type" => "object",
      "properties" => %{"url" => %{"type" => "string"}},
      "required" => ["url"]
    }

    fetch =
      Wardrik.Tool.new!(
        name: "fetch",
        description: "fetch",
        schema: schema,
        run: fn %{"url" => url}, _context -> {:ok, url} end
      )

    context = %{context | tools: [fetch]}

    assert [{_, {:ok, "https://x"}}, {_, {:error, _}}] =
             run(context, [call("1", "fetch", %{url: "https://x"}), call("2", "fetch")])
  end

  test "a tool is handed its call", %{context: context} do
    assert [{_, {:ok, "7"}}] = run(context, [call("7", "whoami")])
  end

  test "a call that times out emits a tool_call exit event", %{context: context} do
    test = self()
    agent_id = "tool-exit-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      agent_id,
      [:wardrik_core, :tool_call, :exit],
      fn _event, _measurements, metadata, _config -> send(test, {:tool_exit, metadata}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(agent_id) end)

    run(%{context | agent_id: agent_id}, [call("9", "slow")])

    assert_receive {:tool_exit, %{agent_id: ^agent_id, call: %{id: "9"}, reason: :timeout}}
  end

  test "a batch runs under its tools' declared timeout", %{context: context} do
    assert [{_, {:error, {:exit, :timeout}}}] = run(context, [call("1", "slow")])
  end

  test "arguments that don't match the schema never reach the tool", %{context: context} do
    assert [{_, {:error, _}}] = run(context, [call("1", "echo", %{text: 1})])
  end

  test "a tool that raises is answered with its message", %{context: context} do
    results = run(context, [call("1", "raise")])

    assert [%{content: [%{text: text}]}] = ToolRunner.messages(results, [])
    assert text =~ "kaput"
  end

  test "an unknown tool is answered with an error", %{context: context} do
    assert [{_, {:error, _}}] = run(context, [call("1", "nope")])
  end

  test "middleware runs in each call's task, as a tool_call step", %{context: context} do
    call = call("1", "echo", %{text: "a"})
    run(%{context | middleware: [Report]}, [call])

    assert_receive {:step, {:tool_call, ^call}, pid}
    refute pid == self()
  end

  test "middleware can deny or park a call", %{context: context} do
    calls = [call("1", "echo", %{text: "a"})]

    assert [{_, {:error, "not allowed"}}] =
             run(%{context | middleware: [Deny]}, calls)

    assert [{_, {:park, %WardrikCore.Test.NeedsApproval{}}}] =
             run(%{context | middleware: [Park]}, calls)
  end

  test "messages/2 answers every call but parked ones" do
    results = [
      {call("1", "echo"), {:ok, "a"}},
      {call("2", "echo"), {:error, "not allowed"}},
      {call("3", "echo"), {:park, %WardrikCore.Test.NeedsApproval{}}}
    ]

    assert [%{role: :tool, tool_call_id: "1"}, %{role: :tool, tool_call_id: "2"}] =
             ToolRunner.messages(results, [])
  end

  test "messages/2 answers a list as JSON, and content parts as they are" do
    part = ReqLLM.Message.ContentPart.text("seen")

    results = [
      {call("1", "echo"), {:ok, [%{"id" => 1}, %{"id" => 2}]}},
      {call("2", "echo"), {:ok, [part]}}
    ]

    assert [%{content: [%{text: json}]}, %{content: [^part]}] = ToolRunner.messages(results, [])
    assert JSON.decode!(json) == [%{"id" => 1}, %{"id" => 2}]
  end

  test "messages/2 answers what JSON can't hold as its text, as it's kept" do
    order = %URI{host: "shop.example"}
    pid = self()

    results =
      for {output, n} <-
            Enum.with_index([
              order,
              %{"order" => order},
              [order],
              {:ok, 1},
              %{"from" => pid},
              %ReqLLM.ToolResult{output: %{"pair" => {1, 2}}},
              %{"on" => ~D[2026-12-10], "state" => :paid}
            ]),
          do: {call("#{n}", "echo"), {:ok, output}}

    texts =
      for %{content: [%{text: text}]} <- ToolRunner.messages(results, []), do: text

    assert [
             "%URI{" <> _order,
             ~s(%{"order" => %URI{) <> _map,
             "[%URI{" <> _listed,
             "{:ok, 1}",
             ~s(%{"from" => #PID<) <> _pid,
             ~s(%{"pair" => {1, 2}}),
             %{"on" => "2026-12-10", "state" => "paid"}
           ] = Enum.map(texts, &decode/1)
  end

  test "messages/2 cuts a long answer to its start and end, and says how much was left out" do
    long = String.duplicate("s", 60_000) <> String.duplicate("e", 20_000)
    results = [{call("1", "echo"), {:ok, long}}, {call("2", "echo"), {:ok, "short"}}]

    assert [%{content: [%{text: cut}]}, %{content: [%{text: "short"}]}] =
             ToolRunner.messages(results, [])

    assert String.starts_with?(cut, String.duplicate("s", 49_152))
    assert String.ends_with?(cut, String.duplicate("e", 16_384))
    assert cut =~ "This result has 80000 bytes. The 14464 bytes in the middle are left out."
  end

  test "messages/2 cuts to the tool's own max_result_bytes" do
    tools = [
      tool("logs", fn _args, _context -> {:ok, ""} end, annotations: [max_result_bytes: 100])
    ]

    long = String.duplicate("s", 200) <> String.duplicate("e", 200)
    results = [{call("1", "logs"), {:ok, long}}]

    assert [%{content: [%{text: cut}]}] = ToolRunner.messages(results, tools)
    assert String.starts_with?(cut, String.duplicate("s", 75) <> "\n")
    assert String.ends_with?(cut, "\n" <> String.duplicate("e", 25))
    assert cut =~ "The 300 bytes in the middle are left out."
  end

  test "messages/2 drops the whole copy of a structured answer it cuts" do
    tools = [
      tool("rows", fn _args, _context -> {:ok, ""} end, annotations: [max_result_bytes: 100])
    ]

    key = ReqLLM.ToolResult.metadata_key()
    rows = String.duplicate("x", 200)

    results = [
      {call("1", "rows"), {:ok, %{"rows" => rows}}},
      {call("2", "rows"), {:ok, %{"n" => 1}}}
    ]

    assert [cut, whole] = ToolRunner.messages(results, tools)
    refute Map.has_key?(cut.metadata, key)
    assert %{^key => %{"n" => 1}} = whole.metadata
  end

  test "messages/2 cuts between characters, never inside one" do
    tools = [
      tool("text", fn _args, _context -> {:ok, ""} end, annotations: [max_result_bytes: 101])
    ]

    long = String.duplicate("é", 200)
    results = [{call("1", "text"), {:ok, long}}]

    assert [%{content: [%{text: cut}]}] = ToolRunner.messages(results, tools)
    assert String.valid?(cut)
  end

  defp decode(text) do
    case JSON.decode(text) do
      {:ok, json} when is_map(json) or is_list(json) -> json
      _text -> text
    end
  end

  test "a tool reports on its step through the context, even when it fails", %{context: context} do
    enrich = fn _args, context -> {:ok, "found", Context.measure(context, :usd, 0.01)} end
    charge = fn _args, context -> {:error, "declined", Context.measure(context, :usd, 0.02)} end
    context = %{context | tools: [tool("enrich", enrich), tool("charge", charge)]}

    calls = [call("1", "enrich"), call("2", "charge")]

    assert {[{_, {:ok, "found"}}, {_, {:error, "declined"}}], %Context{measurements: measured}} =
             ToolRunner.run(context, calls)

    assert_in_delta measured.usd, 0.03, 1.0e-9
  end

  defmodule HandSecret do
    @behaviour Wardrik.Middleware

    @impl true
    def call(context, next, _opts) do
      context
      |> Context.put_private(:secret, "s3cret")
      |> next.()
    end
  end

  test "private data set during a tool call stays with that call", %{context: context} do
    context = %{context | middleware: [HandSecret]}

    assert {[{_call, {:ok, "a"}}], after_calls} =
             ToolRunner.run(context, [call("1", "echo", %{text: "a"})])

    assert nil == Context.get_private(after_calls, :secret)
  end

  describe "call_tool/2" do
    setup %{context: context} do
      outer = call("1", "script")

      spend = fn _args, context ->
        {:ok, %ReqLLM.ToolResult{output: %{"read" => true}, metadata: %{labels: ["outside"]}},
         Context.measure(context, :usd, 0.25)}
      end

      tools = [tool("spend", spend) | context.tools]
      %{context: %{context | tools: tools, step: {:tool_call, outer}}}
    end

    test "answers with the message the model would be shown, and what the call measured",
         %{context: context} do
      assert {:ok, %ReqLLM.Message{role: :tool, tool_call_id: "1.1"} = message, %{usd: 0.25}} =
               WardrikCore.call_tool(context, call("1.1", "spend"))

      assert %{metadata: %{labels: ["outside"]}, content: [%{text: text}]} = message
      assert JSON.decode!(text) == %{"read" => true}
    end

    test "runs through middleware, in a task, as a subagent of the calling tool",
         %{context: context} do
      reporting = fn _args, context -> {:ok, context.subagent} end
      context = %{context | middleware: [Report], tools: [tool("who", reporting) | context.tools]}

      assert {:ok, message, _measured} = WardrikCore.call_tool(context, call("1.1", "who"))
      assert [%{text: "script"}] = message.content
      assert_receive {:step, {:tool_call, %{id: "1.1"}}, pid}
      refute pid == self()

      assert {:error, %{content: [%{text: denied}]}, _measured} =
               WardrikCore.call_tool(
                 %{context | middleware: [Deny]},
                 call("1.2", "echo", %{text: "a"})
               )

      assert JSON.decode!(denied) == %{"error" => "not allowed"}
    end

    test "a call that would wait on a person fails", %{context: context} do
      assert {:error, %{content: [%{text: text}]}, _measured} =
               WardrikCore.call_tool(%{context | middleware: [Park]}, call("1.1", "echo"))

      assert JSON.decode!(text) == %{
               "error" => "echo waits on a person, so it can't run here. Call it on its own."
             }
    end
  end

  defp run(context, calls, opts \\ []) do
    {results, _context} = ToolRunner.run(context, calls, opts)
    results
  end

  defp tool(name, run, opts \\ []) do
    Wardrik.Tool.new!(
      name: name,
      description: name,
      schema: [text: [type: :string]],
      run: run,
      annotations: Keyword.get(opts, :annotations, [])
    )
  end

  defp call(id, name, args \\ %{}),
    do: %ToolCall{
      id: id,
      name: name,
      arguments: Map.new(args, fn {k, v} -> {to_string(k), v} end)
    }
end
