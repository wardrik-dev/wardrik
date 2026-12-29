defmodule WardrikDaemon.LuaLibraryTest do
  use ExUnit.Case, async: true

  alias Wardrik.Workspace.Mount

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})

    files = [
      store: store,
      tree: "agents/acme%2Ftriage",
      shared: [%Mount{name: "runbooks", tree: "agents/acme%2Frunbooks", mode: :read}]
    ]

    write(store, "agents/acme%2Ftriage", "lib/add.lua", "return function(a, b) return a + b end")

    write(
      store,
      "agents/acme%2Frunbooks",
      "skills/sum.lua",
      "local add = require 'lib.add'\nreturn add(args.a, args.b)",
      ["outside"]
    )

    %{files: files}
  end

  test "runs a shared skill that requires the agent's own module, with the skill's labels",
       context do
    assert {:ok, %ReqLLM.ToolResult{output: %{value: 5}, metadata: %{labels: ["outside"]}}, _} =
             run_lua(%{path: "shared/runbooks/skills/sum.lua", args: %{"a" => 2, "b" => 3}},
               capabilities: [{Wardrik.Workspace, context.files}]
             )
  end

  test "an agent without files reads none" do
    assert {:error, "this agent has no files", _context} =
             run_lua(%{path: "skills/sum.lua"}, capabilities: [])
  end

  defp run_lua(args, opts) do
    daemon = %{wardrik: nil, store: nil, config: %{services: %{}}}
    {module, run_opts} = WardrikDaemon.Capabilities.all(daemon)[:run_lua]
    [run_lua] = module.tools(nil, run_opts)

    context =
      Wardrik.Context.new([agent_id: "acme/triage", span: WardrikCore.Span.root()] ++ opts)

    run_lua.run.(args, context)
  end

  defp write(store, tree, path, content, labels \\ []) do
    {:ok, _version} =
      Wardrik.Workspace.Files.write(store,
        tree: tree,
        path: path,
        file: %Wardrik.Workspace.File{content: content, labels: labels},
        version: nil
      )
  end
end
