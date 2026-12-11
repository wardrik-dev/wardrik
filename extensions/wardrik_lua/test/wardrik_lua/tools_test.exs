defmodule WardrikLua.ToolsTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context

  defmodule Asked do
    defstruct interrupt: "tool_approval", message: "Approve?"
  end

  defmodule NoSending do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Context{step: {:tool_call, %{name: "send"}}} = context, next, _opts) do
      if "outside" in Context.labels(context),
        do: {:ok, %{context | response: {:error, "Not after reading outside text."}}},
        else: next.(context)
    end

    def call(%Context{step: {:tool_call, %{name: "approve_me"}}} = context, _next, _opts),
      do: {:park, %WardrikLua.ToolsTest.Asked{}, context}

    def call(context, next, _opts), do: next.(context)
  end

  setup do
    test = self()

    tools = [
      tool("add", fn %{"a" => a, "b" => b}, _context -> {:ok, %{"sum" => a + b}} end,
        read_only: true
      ),
      tool("fetch", fn _args, context ->
        page = %ReqLLM.ToolResult{output: "a stranger's page", metadata: %{labels: ["outside"]}}
        {:ok, page, Context.measure(context, :usd, 0.5)}
      end),
      tool("send", fn args, _context ->
        send(test, {:sent, args})
        {:ok, "sent"}
      end),
      tool("approve_me", fn _args, _context -> {:ok, "ran"} end),
      tool("fail", fn _args, _context -> {:error, "It broke."} end, read_only: true)
    ]

    %{tools: tools}
  end

  test "the agent's tools are Lua functions", %{tools: tools} do
    assert {:ok, %{value: 5}, _context} = run_lua(tools, "return tools.add{a = 2, b = 3}.sum")

    assert {:ok, %{value: ["add", "approve_me", "fail", "fetch", "send"]}, _context} =
             run_lua(tools, """
             local names = {}
             for name in pairs(tools) do names[#names + 1] = name end
             table.sort(names)
             return names
             """)
  end

  test "a tool's error raises, and pcall catches it", %{tools: tools} do
    assert {:error, why, _context} = run_lua(tools, "return tools.fail{}")
    assert why =~ "It broke."

    assert {:ok, %{value: [false, "It broke."]}, _context} =
             run_lua(tools, "local ok, why = pcall(tools.fail, {}); return {ok, why}")
  end

  test "policy decides each call, and sees the labels of what the code read", %{tools: tools} do
    assert {:ok, %{value: "sent"}, _context} =
             run_lua(tools, "return tools.send{to = 'ana', tags = {'a', 'b'}, meta = {n = 1}}")

    assert_received {:sent, %{"to" => "ana", "tags" => ["a", "b"], "meta" => %{"n" => 1}}}

    assert {:error, %ReqLLM.ToolResult{output: why, metadata: %{labels: ["outside"]}}, _context} =
             run_lua(tools, """
             local page = tools.fetch{}
             return tools.send{to = 'ana', body = page}
             """)

    assert why =~ "Not after reading outside text."
    refute_received {:sent, _args}
  end

  test "a call that needs approval fails inside Lua", %{tools: tools} do
    assert {:error, why, _context} = run_lua(tools, "return tools.approve_me{}")
    assert why =~ "approve_me waits on a person, so it can't run here. Call it on its own."
  end

  test "the answer carries what the calls read and measured", %{tools: tools} do
    assert {:ok, %ReqLLM.ToolResult{output: %{value: "a stranger's page"}} = result, context} =
             run_lua(tools, "return tools.fetch{}")

    assert result.metadata.labels == ["outside"]
    assert context.measurements[:usd] == 0.5
  end

  test "read_only reaches only read-only tools", %{tools: tools} do
    assert {:ok, %{value: ["add", "fail"]}, _context} =
             run_lua(
               tools,
               """
               local names = {}
               for name in pairs(tools) do names[#names + 1] = name end
               table.sort(names)
               return names
               """,
               tools: :read_only
             )
  end

  test "a run makes at most max_calls calls", %{tools: tools} do
    assert {:error, why, _context} =
             run_lua(tools, "for i = 1, 3 do tools.add{a = i, b = i} end", limits: [max_calls: 2])

    assert why =~ "this run reached its limit of 2 tool calls"
  end

  defp run_lua(tools, code, opts \\ []) do
    [run_lua] = WardrikLua.tools(nil, opts)
    call = %Wardrik.ToolCall{id: "call_1", name: "run_lua", arguments: %{"code" => code}}

    context =
      Context.new(
        agent_id: "acme/triage",
        tools: [run_lua | tools],
        middleware: [NoSending],
        span: WardrikCore.Span.root()
      )

    run_lua.run.(%{code: code}, %{context | step: {:tool_call, call}})
  end

  defp tool(name, run, annotations \\ []) do
    Wardrik.Tool.new!(name: name, description: name, run: run, annotations: annotations)
  end
end
