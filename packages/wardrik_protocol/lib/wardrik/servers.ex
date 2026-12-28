defmodule Wardrik.Servers do
  @moduledoc """
  Operations on the MCP servers an owner keeps for agents.

      Wardrik.Servers.put(scope,
        owner: "acme",
        name: "crm",
        url: "https://crm.example/mcp",
        auth: %{none: %{}}
      )
      #=> {:ok, %Wardrik.ServerAdded{server: "crm", connected: true}}

  Your resolver gives each agent the servers it reaches. Using another owner's is
  `mcp_server.use` on `{:mcp_server, owner}`. Your authorizer decides whether to allow it.

  Saving a server with `trusted: true` also needs `mcp_server.trust` on `{:mcp_server, owner}`. An
  agent that reads a trusted server's results can still call its gated tools without approval.
  """

  use Wardrik.Operations.Functions, prefix: "servers"
end
