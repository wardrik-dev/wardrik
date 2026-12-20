defmodule WardrikDaemon.ToolSetsTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.ToolSets

  test "gives the assistant's set its tools, and keeps other entries as they are" do
    tools = ToolSets.expand(["assistant", "github/*"])

    assert List.last(tools) == "github/*"
    assert ~w(agents/* org_agent_create ops/agent.forget settings web_search) -- tools == []
    assert tools == Enum.uniq(tools)
    assert %{"assistant" => _tools} = ToolSets.all()
  end
end
