defmodule Wardrik.Resolver.Nobody do
  @moduledoc """
  A resolver that assigns no agent to a user. Use it to try Wardrik, or for agents that belong to no
  user, such as one support agent that every customer asks.

  `Wardrik.Resolver` shows how to write your own, and [Connect agents to your
  users](users-and-agents.md) shows when to.

      Wardrik.start_link(
        name: MyApp.AgentRuntime,
        authorizer: {Wardrik.Authorizer.AllowAll, []},
        resolver: {Wardrik.Resolver.Nobody, []}
      )

  Agents can use the tools in Wardrik's `:capabilities`. They can't use these:

    * MCP servers, including the servers in Wardrik's `:mcp`. A resolver says which servers each agent
      reaches.
    * The `agents/*`, `self/*` and `ops/` tools. They act for the agent's user.
    * Stored credentials when a trigger asks. When a user asks, tools still get that user's
      credentials.

  To give agents any of these, write a `Wardrik.Resolver` that returns each agent's user.
  """

  @behaviour Wardrik.Resolver

  @impl true
  def resolve(_request, _opts), do: {:ok, %Wardrik.Resolved{}}
end
