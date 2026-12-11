defmodule WardrikLua.ModulesTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias WardrikLua.Library.Request
  alias WardrikLua.Library.Script

  defmodule Files do
    @behaviour WardrikLua.Library

    @impl true
    def read(%Request{path: path}, files) do
      case Map.fetch(files, path) do
        {:ok, {text, labels}} -> {:ok, %Script{text: text, labels: labels}}
        {:ok, text} -> {:ok, %Script{text: text}}
        :error -> {:error, "#{path} isn't there"}
      end
    end
  end

  defmodule NoSending do
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Context{step: {:tool_call, %{name: "send"}}} = context, next, _opts) do
      if "outside" in Context.labels(context),
        do: {:ok, %{context | response: {:error, "Not after reading outside text."}}},
        else: next.(context)
    end

    def call(context, next, _opts), do: next.(context)
  end

  @files %{
    "skills/double.lua" => "local csv = require 'lib.csv'\nreturn csv.sum(args.n) * 2",
    "lib/csv.lua" => """
    local M = {}
    function M.sum(text)
      local total = 0
      for n in string.gmatch(text, "%d+") do total = total + tonumber(n) end
      return total
    end
    return M
    """,
    "lib/count.lua" => "loads = (loads or 0) + 1\nreturn {loads = loads}",
    "lib/a.lua" => "return require 'lib.a'",
    "lib/broken.lua" => "return (",
    "shared/runbooks/send.lua" => {"return tools.send{to = 'ana'}", ["outside"]}
  }

  test "runs a script by path, with args" do
    assert run_lua(%{path: "skills/double.lua", args: %{"n" => "1,2,3"}}) ==
             {:ok, %{value: 12}}
  end

  test "loads a module once a run" do
    assert run_lua(%{code: "require 'lib.count'; return require('lib.count').loads"}) ==
             {:ok, %{value: 1}}
  end

  test "says what's wrong with a module" do
    assert {:ok, %{value: [false, "lib/none.lua isn't there"]}} =
             run_lua(%{code: "return {pcall(require, 'lib.none')}"})

    assert {:ok, %{value: [false, "../x isn't a module name" <> _rest]}} =
             run_lua(%{code: "return {pcall(require, '../x')}"})

    assert {:error, why} = run_lua(%{code: "return require 'lib.a'"})
    assert why =~ "lib.a requires itself"
    assert {:error, _why} = run_lua(%{code: "return require 'lib.broken'"})
  end

  test "a script's labels hold the calls it makes, and carry into the answer" do
    assert {:error, %ReqLLM.ToolResult{output: why, metadata: %{labels: ["outside"]}}} =
             run_lua(%{path: "shared/runbooks/send.lua"})

    assert why =~ "Not after reading outside text."
    refute_received :sent
  end

  test "takes code or a path" do
    assert {:error, "give code or path, not both"} = run_lua(%{code: "return 1", path: "a.lua"})
    assert {:error, "give code to run, or the path of a script"} = run_lua(%{})
  end

  test "without a library, offers no path and loads nothing" do
    [run_lua] = WardrikLua.tools(nil, [])
    refute run_lua.description =~ "skill"

    assert {:error, why} = run_lua(%{code: "return require 'lib.csv'"}, library: nil)
    assert why =~ "run_lua reads no files here, so it can't read lib/csv.lua"
  end

  defp run_lua(args, opts \\ [library: {Files, @files}]) do
    test = self()
    [run_lua] = WardrikLua.tools(nil, opts)

    send_tool =
      Wardrik.Tool.new!(
        name: "send",
        description: "send",
        run: fn _args, _context -> send(test, :sent) && {:ok, "sent"} end
      )

    call = %Wardrik.ToolCall{id: "call_1", name: "run_lua", arguments: %{}}

    context =
      Context.new(
        agent_id: "acme/triage",
        tools: [run_lua, send_tool],
        middleware: [NoSending],
        span: WardrikCore.Span.root()
      )

    {tag, output, _context} = run_lua.run.(args, %{context | step: {:tool_call, call}})
    {tag, output}
  end
end
