defmodule Wardrik.Connections do
  @moduledoc """
  Operations on the caller's own connected accounts: each OAuth app they may sign in with.

  An agent's tools can then act in the person's account at the service. `Wardrik.Providers` keeps
  the OAuth apps, and [Credentials](https://hexdocs.pm/wardrik/credentials.html) introduces
  sign-in.

      Wardrik.Connections.connect(scope, "linear")
      #=> {:ok, %Wardrik.Connecting{provider: "linear", connected: false, authorization: %{"url" => "..."}}}

  Authorized on `{:connection, principal_id}`, the caller's own.
  """

  use Wardrik.Operations.Functions, prefix: "connections"
end
