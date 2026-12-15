defmodule WardrikDaemon.ComputersTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Computers
  alias WardrikDaemon.Config

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})
    %{store: Wardrik.Store.scope(store, "wardrik_daemon")}
  end

  test "offers each computer's tools by its name, to the orgs that use it", context do
    wardrik = Module.concat(__MODULE__, Offered)
    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{sprites: [], has_more: false}))

    config = %Config{
      org: "platform",
      orgs: %{"payments" => entry(["app"])},
      computers: %Config.Computers{
        adapter:
          {WardrikComputer.Sprites, token: "t0k", req_options: [plug: {Req.Test, __MODULE__}]},
        templates: [{"app", [image: "node:24"]}, {"api", [image: "node:24"]}]
      }
    }

    [child] = Computers.children(wardrik, config)
    start_supervised!(child)
    capabilities = Computers.capabilities(wardrik, context.store, config)
    assert Enum.map(capabilities, &elem(&1, 0)) == ["app", "api"]

    assert list_tools(context, capabilities, "payments") ==
             ~w(app__run app__write app__view app__serve app__delete)

    assert "api__run" in list_tools(context, capabilities, "platform")
    assert list_tools(context, capabilities, "growth") == []
  end

  test "starts nothing without computers" do
    assert Computers.children(__MODULE__, %Config{}) == []
  end

  defp list_tools(context, capabilities, owner) do
    {:ok, record} =
      AgentRecords.create(context.store, owner: owner, name: "builder", source: :api)

    agent = Wardrik.Context.new(agent_id: record.id)
    for {_name, {module, opts}} <- capabilities, tool <- module.tools(agent, opts), do: tool.name
  end

  defp entry(computers),
    do: %{
      mcp: [],
      harnesses: [],
      rest: [],
      computers: computers,
      channels: [],
      notify: [],
      policy: nil
    }
end
