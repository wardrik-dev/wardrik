defmodule Wardrik.Connections do
  @moduledoc """
  Connects a user's own accounts on other services, such as their Linear or GitHub account, so
  that agents can act in them for that user.

  Use it for the page of your app with a "Connect Linear" button. It's the same sign-in that a web
  app uses for "Sign in with GitHub": `connect/2` returns the URL to send the user to. After the
  user signs in, an agent's tools can use the account when they work for that user.

  `Wardrik.Providers` saves the OAuth app that the sign-in uses.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) sets up a first sign-in.

      Wardrik.Connections.connect(scope, "linear")
      #=> {:ok, %Wardrik.Connecting{provider: "linear", connected: false, authorization: %{"url" => "..."}}}

  A user can connect only their own accounts. Your authorizer decides each call on `{:connection,
  principal_id}`, where `principal_id` is the ID of the user in the scope.
  """

  use Wardrik.Operations.Functions, prefix: "connections"
end
