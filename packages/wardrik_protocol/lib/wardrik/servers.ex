defmodule Wardrik.Servers do
  @moduledoc """
  Adds MCP servers while your app runs. An MCP server offers tools to agents over a standard
  protocol, so one URL can give an agent every tool of a service such as Linear.

  Use it for the page of your app where a team connects the services that its agents use. If you
  know the servers in advance, put them in Wardrik's `:mcp` option instead. [MCP
  servers](https://hexdocs.pm/wardrik/servers.html) connects a first one. The owner in each call
  is a user, a team or anything else that your app names. [Who may do
  what](https://hexdocs.pm/wardrik/access.html) introduces owners.

      Wardrik.Servers.put(scope,
        owner: "acme",
        name: "crm",
        url: "https://crm.example/mcp",
        auth: %{none: %{}}
      )
      #=> {:ok, %Wardrik.ServerAdded{server: "crm", connected: true}}

  Your resolver gives each agent the servers that it can use. When an agent uses another owner's
  server, your authorizer decides whether to allow it, with the action `mcp_server.use` on
  `{:mcp_server, owner}`.

  Saving a server with `trusted: true` also needs `mcp_server.trust` on `{:mcp_server, owner}`. An
  agent that reads a trusted server's results can still call its gated tools without approval.
  """

  use Wardrik.Operations.Functions, prefix: "servers"
end
