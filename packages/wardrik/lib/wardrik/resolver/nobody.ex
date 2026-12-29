defmodule Wardrik.Resolver.Nobody do
  @moduledoc """
  A resolver that assigns no agent to a user. Use it to try Wardrik, or for agents that need nobody's
  accounts.

      Wardrik.start_link(
        name: MyApp.AgentRuntime,
        authorizer: {Wardrik.Authorizer.AllowAll, []},
        resolver: {Wardrik.Resolver.Nobody, []}
      )

  Agents can use the tools in Wardrik's `:capabilities`. They can't use these, which belong to a
  user or which a resolver gives:

    * a user's stored credentials and connected accounts
    * MCP servers, including the servers in Wardrik's `:mcp`
    * the `agents/*`, `self/*` and `ops/` tools, which act for a user

  To give agents any of these, write a `Wardrik.Resolver` that returns each agent's user.
  """

  @behaviour Wardrik.Resolver

  @impl true
  def resolve(_request, _opts), do: {:ok, %Wardrik.Resolved{}}
end
