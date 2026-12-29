defmodule Wardrik.ServerAdded do
  @moduledoc """
  The result of adding an MCP server: agents can use the server now, or someone must sign in to it
  first.

  `Wardrik.Servers.put/2` returns it. [MCP servers](https://hexdocs.pm/wardrik/servers.html)
  introduces MCP servers.

    * `:server` - its name.
    * `:connected` - whether its agents can call it now.
    * `:authorization` - where someone signs in to it first, or `nil`.
  """

  use Wardrik.Type,
    schema: ["server_added"],
    fields: [server: "server", connected: "connected", authorization: "authorization"]
end
