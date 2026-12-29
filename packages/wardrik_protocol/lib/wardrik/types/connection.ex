defmodule Wardrik.Connection do
  @moduledoc """
  A service that a user can connect their account on, such as GitHub, and whether they have
  connected it. Use it to draw one row of a page that lists a user's accounts.

  `Wardrik.Connections.list/1` returns them.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) introduces sign-in.

    * `:provider` - its name: an OAuth app's, or an MCP server's that makes its own sign-in.
    * `:connected` - whether the caller holds it.
    * `:signing_in` - whether a sign-in the caller started is under way.
  """

  use Wardrik.Type,
    schema: ["connection"],
    fields: [provider: "provider", connected: "connected", signing_in: "signing_in"]
end
