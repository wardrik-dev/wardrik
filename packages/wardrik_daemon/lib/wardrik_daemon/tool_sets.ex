defmodule WardrikDaemon.ToolSets do
  @moduledoc """
  Names that stand for several `tools` entries. An agent whose `tools` lists `assistant` gets every
  entry of the set, and each release can add to the set.

      tools: [assistant]

    * `assistant` - the tools of the assistant that `wardrik init` writes: `self/*`, `agents/*`,
      `agent_create`, `org_agent_create`, the operations it runs the deployment with, workflows
      and the suggestions it reads among them, `settings`,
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
                ops/connections.connect ops/connections.disconnect ops/workflows.list
                ops/workflows.get ops/workflows.secrets ops/workflows.check ops/workflows.put ops/workflows.remove
                ops/workflows.run ops/workflow_runs.list ops/workflow_runs.get
                ops/workflow_runs.cancel ops/workflow_runs.rerun ops/workflow_runs.stats
                ops/suggestions.list ops/suggestions.get ops/failures.get
                settings
                help files web_search
                run_lua)

  @sets %{"assistant" => @assistant}

  @doc "Returns the sets in the shape that Wardrik's `:tool_sets` option takes."
  @spec all() :: %{String.t() => [String.t()]}
  def all, do: @sets

  @doc "Returns `tools` with each set's name replaced by the set's entries."
  @spec expand([String.t()]) :: [String.t()]
  def expand(tools), do: Wardrik.ToolSets.expand(@sets, tools)
end
