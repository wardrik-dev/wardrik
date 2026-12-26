defmodule WardrikDaemon.HarnessesTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})
    store = Wardrik.Store.scope(store, "wardrik_daemon")
    wardrik = Module.concat(__MODULE__, "W#{System.unique_integer([:positive])}")

    dir =
      Path.join(
        System.tmp_dir!(),
        "harnesses_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(dir) end)

    config = %Config{
      org: "platform",
      orgs: %{"payments" => %{entry() | harnesses: ["claude"]}},
      harnesses: [{"claude", [command: "claude-agent-acp"]}, {"codex", [command: "codex-acp"]}],
      checkouts: [{"core", [path: dir]}]
    }

    start_supervised!(
      {WardrikACP,
       name: WardrikDaemon.Harnesses.acp(wardrik),
       worktrees: Path.join(dir, "worktrees"),
       checkouts: config.checkouts,
       harnesses: config.harnesses}
    )

    %{store: store, wardrik: wardrik, config: config}
  end

  test "names a tool after each harness, for the orgs that use it", context do
    capabilities =
      WardrikDaemon.Harnesses.capabilities(context.wardrik, context.store, context.config)

    assert ["claude", "codex"] = Enum.map(capabilities, &elem(&1, 0))

    offered = fn owner ->
      {:ok, record} =
        AgentRecords.create(context.store, owner: owner, name: "builder", source: :api)

      agent = Wardrik.Context.new(agent_id: record.id)

      for {_name, {module, opts}} <- capabilities,
          tool <- module.tools(agent, opts),
          do: tool.name
    end

    assert offered.("payments") == ["claude"]
    assert offered.("platform") == ["codex"]
    assert offered.("growth") == []
  end

  test "a harness without checkouts takes a task and a work name", context do
    acp = Module.concat(context.wardrik, NoCheckouts)

    dir =
      Path.join(
        System.tmp_dir!(),
        "harnesses_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(dir) end)

    start_supervised!(
      {WardrikACP,
       name: acp,
       worktrees: Path.join(dir, "worktrees"),
       checkouts: [],
       harnesses: [{"claude", [command: "claude-agent-acp"]}]},
      id: acp
    )

    agent = Wardrik.Context.new(agent_id: "a")
    [tool] = WardrikACP.tools(agent, name: acp, harnesses: "claude")

    assert tool.schema["required"] == ["task", "work"]
    assert Map.keys(tool.schema["properties"]) == ["task", "work"]
  end

  defp entry,
    do: %{mcp: [], harnesses: [], rest: [], computers: [], channels: [], notify: [], policy: nil}
end
