defmodule WardrikLua do
  @moduledoc """
  Lua 5.3 for agents, as the `run_lua` tool.

  Application integration fragment. Start the required processes before calling these functions.
  See the [package README](https://github.com/wardrik-dev/wardrik/tree/main/extensions/wardrik_lua#readme) for complete setup.

      children = [
        {MyApp.AgentRuntime,
         capabilities: [run_lua: {WardrikLua, limits: [timeout_ms: :timer.seconds(30)]}]}
      ]

      Wardrik.Agent.define(scope, "agt_triage",
        model: "anthropic:claude-haiku-4-5",
        tools: ["run_lua", "files"]
      )

  If you use `WardrikCore` without Wardrik, put the same entry in the agent's `:capabilities`.

  The code calls the agent's other tools as Lua functions, so one run can do work that would take
  the model many calls:

      local lines = {}
      for _, file in ipairs(tools.list_files{pattern = "inbox/*.md"}.files) do
        lines[file.path] = tools.read_file{path = file.path}.lines
      end
      return lines

  It reaches nothing else: no files, network or environment of the node. The agent's policy
  decides each call it makes. See `WardrikLua.Tools` and `WardrikLua.Sandbox`.

  ## Options

    * `:limits` - bounds for each run. See `WardrikLua.Sandbox.Limits`.
    * `:tools` - which of the agent's tools the code may call: `:all` (the default) or
      `:read_only`. With `:read_only`, `run_lua` is read only itself, so a policy that allows
      read-only tools allows it, and a run lost in a restart runs again.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias WardrikLua.Sandbox
  alias WardrikLua.Sandbox.Limits
  alias WardrikLua.Tools

  @description """
  Run a chunk of Lua 5.3 and get the value it returns.

  Use it for anything you'd otherwise work out by hand: arithmetic and statistics, filtering or reshaping data, parsing and formatting strings, a loop, a small simulation. Prefer it whenever being exactly right matters.

  Use it also to do many tool calls in one step. Your other tools are Lua functions in the table `tools`, each taking one table of named arguments: `tools.read_file{path = "notes.md"}`. Name a tool whose name isn't a Lua name as `tools["my-tool"]{...}`. A call returns what the tool answers, decoded from JSON, or raises its error; catch one with `pcall`. Each call is decided by the same rules as yours. A call that needs a person's approval fails here: make it on its own.

  Write a chunk that ends in `return`, or nothing comes back. A table returns as an object, or as an array when its keys are 1..n. `string`, `table`, `math`, `utf8`, `os.time` and `os.date` are there, and `json.encode` and `json.decode`.

  Return JSON-compatible data: strings must be valid UTF-8, and functions and cyclic tables can't be returned. Object keys must be strings, numbers or booleans; they become strings and must stay unique.

  The VM reaches nothing but your tools: no files, no network, no environment and no `require`.
  """

  @returned_nothing "the chunk ran and returned nothing; end it with `return <value>` to get a value back"

  @impl Wardrik.Capability
  def tools(_context, opts) do
    limits =
      opts
      |> Keyword.get(:limits, [])
      |> Limits.new()

    reach = Keyword.get(opts, :tools, :all)

    [
      Wardrik.Tool.new!(
        name: "run_lua",
        description: @description,
        schema: [
          code: [
            type: :string,
            required: true,
            doc: "The Lua chunk to run, ending in `return <value>`"
          ]
        ],
        run: fn %{code: code}, context -> run(code, context, limits, reach) end,
        annotations: annotations(reach, limits)
      )
    ]
  end

  defp run(code, context, limits, reach) do
    calls = Tools.new(context, max_calls: limits.max_calls, reach: reach)

    try do
      outcome = Sandbox.run(code, limits, &Tools.install(&1, calls))

      labels =
        calls
        |> Tools.messages()
        |> Context.labels()

      context = Context.add_reported(context, Tools.total(calls))
      answer(outcome, labels, context)
    after
      Tools.delete(calls)
    end
  end

  defp answer({:ok, nil}, labels, context),
    do: {:ok, label(%{value: nil, note: @returned_nothing}, labels), context}

  defp answer({:ok, value}, labels, context), do: {:ok, label(%{value: value}, labels), context}
  defp answer({:error, message}, labels, context), do: {:error, label(message, labels), context}

  defp label(output, []), do: output
  defp label(output, labels), do: %ReqLLM.ToolResult{output: output, metadata: %{labels: labels}}

  # The run's own timeout stops it first, with a message naming it.
  defp annotations(reach, limits) do
    reach
    |> reading()
    |> Keyword.put(:timeout, timeout(limits.timeout_ms))
  end

  defp reading(:read_only), do: [read_only: true, idempotent: true]
  defp reading(:all), do: []

  defp timeout(:infinity), do: :infinity
  defp timeout(ms), do: ms + :timer.seconds(5)
end
