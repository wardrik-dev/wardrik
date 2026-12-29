defmodule WardrikLua do
  @moduledoc """
  Lets agents write small programs and run them. An agent gets the tool `run_lua`, which runs Lua
  code that can call the agent's other tools.

  Use it when an agent would otherwise make many calls to do one job, such as reading forty files
  to count something. The agent writes one loop, and the model reads only the result. The code
  runs in a sandbox: it can't reach your app, its files or the network.

  Add `WardrikLua` to your runtime as a capability. A capability is a named set of tools that an
  agent's definition can ask for: see [Define
  agents](https://hexdocs.pm/wardrik/definitions.html).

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

  ## Skills

  With a `:library`, an agent keeps scripts as files and runs them by path, with arguments its
  code reads as `args`:

      {"path": "skills/triage.lua", "args": {"since": "2026-12-01"}}

  Code loads modules from the same files with `require`. See `WardrikLua.Modules`.

  ## Options

    * `:limits` - bounds for each run. See `WardrikLua.Sandbox.Limits`.
    * `:tools` - which of the agent's tools the code may call: `:all` (the default) or
      `:read_only`. With `:read_only`, `run_lua` is read only itself, so a policy that allows
      read-only tools allows it, and a run lost in a restart runs again.
    * `:library` - a `{module, opts}` tuple that says where scripts and modules come from. See
      `WardrikLua.Library`. Without one, code runs only as given.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias WardrikLua.Modules
  alias WardrikLua.Run
  alias WardrikLua.Sandbox
  alias WardrikLua.Sandbox.Limits
  alias WardrikLua.Tools

  @description """
  Run Lua 5.3 and get the value it returns.

  Use it for anything you'd otherwise work out by hand: arithmetic and statistics, filtering or reshaping data, parsing and formatting strings, a loop, a small simulation. Prefer it whenever being exactly right matters.

  Use it also to do many tool calls in one step. Your other tools are Lua functions in the table `tools`, each taking one table of named arguments: `tools.read_file{path = "notes.md"}`. Name a tool whose name isn't a Lua name as `tools["my-tool"]{...}`. A call returns what the tool answers, decoded from JSON, or raises its error; catch one with `pcall`. Each call is decided by the same rules as yours. A call that needs a person's approval fails here: make it on its own.

  Write a chunk that ends in `return`, or nothing comes back. A table returns as an object, or as an array when its keys are 1..n. `string`, `table`, `math`, `utf8`, `os.time` and `os.date` are there, and `json.encode` and `json.decode`. The table `args` holds the `args` you give.

  Return JSON-compatible data: strings must be valid UTF-8, and functions and cyclic tables can't be returned. Object keys must be strings, numbers or booleans; they become strings and must stay unique.
  """

  @sealed """
  The VM reaches nothing but your tools: no files, no network, no environment and no `require`.
  """

  @library """
  Keep code you'll run again as a skill: write it to a file, such as `skills/triage.lua`, and run it with `path` instead of `code`. The script reads its inputs from `args`. `require "lib.csv"` loads `lib/csv.lua` from your files, and `require "shared.<name>.csv"` loads a file from a shared tree. The VM reads your files only through `path` and `require`. It has no network and no environment.
  """

  @returned_nothing "the chunk ran and returned nothing; end it with `return <value>` to get a value back"

  @impl Wardrik.Capability
  def tools(_context, opts) do
    limits =
      opts
      |> Keyword.get(:limits, [])
      |> Limits.new()

    reach = Keyword.get(opts, :tools, :all)

    library =
      opts
      |> Keyword.get(:library)
      |> entry()

    {description, schema} = offer(library)
    annotations = annotations(reach, limits)
    settings = [limits: limits, reach: reach, library: library]

    [
      Wardrik.Tool.new!(
        name: "run_lua",
        description: description,
        schema: schema,
        run: fn args, context -> run(args, context, settings) end,
        annotations: annotations
      )
    ]
  end

  defp entry(nil), do: nil
  defp entry(library), do: Context.entry(library)

  defp offer(nil),
    do: {@description <> "\n" <> @sealed, [code: code_option(true), args: args_option()]}

  defp offer(_library) do
    path = [type: :string, doc: "The path of a script in your files to run instead of `code`"]

    {@description <> "\n" <> @library,
     [code: code_option(false), path: path, args: args_option()]}
  end

  defp code_option(required?),
    do: [
      type: :string,
      required: required?,
      doc: "The Lua chunk to run, ending in `return <value>`"
    ]

  defp args_option,
    do: [type: :map, default: %{}, doc: "Values the code reads as the table `args`"]

  defp run(args, context, settings) do
    run = Run.new(context, settings)

    try do
      outcome =
        with {:ok, code} <- code(run, args[:code], args[:path]) do
          Sandbox.run(code, run.limits, &install(&1, run, args[:args]))
        end

      labels =
        run
        |> Run.messages()
        |> Context.labels()

      measured = Run.total(run)
      answer(outcome, labels, Context.add_reported(context, measured))
    after
      Run.delete(run)
    end
  end

  defp code(_run, code, nil) when is_binary(code), do: {:ok, code}
  defp code(run, nil, path) when is_binary(path), do: Modules.read(run, path)
  defp code(_run, nil, nil), do: {:error, "give code to run, or the path of a script"}
  defp code(_run, _code, _path), do: {:error, "give code or path, not both"}

  defp install(lua, run, args) do
    lua
    |> Tools.install(run)
    |> Modules.install(run)
    |> Lua.set!([:args], args)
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
