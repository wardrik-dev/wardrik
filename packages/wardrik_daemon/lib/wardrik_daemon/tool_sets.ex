defmodule WardrikDaemon.ToolSets do
  @moduledoc """
  Names that stand for several `tools` entries. An agent whose `tools` lists `assistant` gets every
  entry of the set, and each release can add to the set.

      tools: [assistant]

    * `assistant` - the tools of the assistant that `wardrik init` writes: `self/*`, `agents/*`,
      `agent_create`, `org_agent_create`, the operations it runs the deployment with, `settings`,
      `help`, `files`, `web_search` and `run_lua`. The operations are named one by one rather
      than as `ops/read`, so that `tools_open` lists each one by name.

  The tools act with the agent's own roles, and its policy decides which calls ask a person.
  """

  @assistant ~w(self/* agents/* agent_create org_agent_create ops/agent.runs ops/agent.timeline
                ops/agent.resolved ops/interrupts.list ops/deployment.runtime
                ops/agent.trigger_pause ops/agent.trigger_resume ops/policies.list
                ops/policies.check ops/policies.put ops/agent.policy_replay ops/policies.remove
                ops/knowledge.list ops/knowledge.put ops/agent.stop ops/agent.cancel
                ops/agent.clear ops/agent.forget ops/agent.move ops/prices.list ops/prices.put
                ops/prices.remove ops/deployment.reload ops/audit.list ops/connections.list
                ops/connections.connect ops/connections.disconnect settings help files web_search
                run_lua)

  @sets %{"assistant" => @assistant}

  @doc "Returns the sets, as Wardrik's `:tool_sets` option takes them."
  @spec all() :: %{String.t() => [String.t()]}
  def all, do: @sets

  @doc "Returns `tools` with each set's name replaced by the set's entries."
  @spec expand([String.t()]) :: [String.t()]
  def expand(tools), do: Enum.flat_map(tools, &Map.get(@sets, &1, [&1]))
end
