defmodule Wardrik.Connecting do
  @moduledoc """
  The result of connecting an account: the account is connected, or the person must sign in at a
  URL first.

  `Wardrik.Connections.connect/2` returns it.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) introduces sign-in.

    * `:provider` - its name.
    * `:connected` - whether the caller holds it already.
    * `:authorization` - where to sign in where it isn't held yet: `"url"`, and for a device
      sign-in the `"code"` to enter there.
  """

  use Wardrik.Type,
    schema: ["connecting"],
    fields: [provider: "provider", connected: "connected", authorization: "authorization"]
end
