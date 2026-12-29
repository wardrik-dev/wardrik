defmodule Wardrik.Providers do
  @moduledoc """
  Saves the OAuth apps that people sign in with when they connect an account, such as the app that
  you register with Linear or Google.

  An OAuth app is what a service gives you when you register with it, such as a client ID and a
  secret. In a web app, you put these in the configuration of the library that signs users in.
  Save them here instead when a team adds its own while your app runs. Then `Wardrik.Connections`
  signs a person in with the app.

  [Credentials](https://hexdocs.pm/wardrik/credentials.html) sets up a first sign-in. The owner in
  each call is a user, a team or anything else that your app names. [Who may do
  what](https://hexdocs.pm/wardrik/access.html) introduces owners.

      Wardrik.Providers.put(scope, owner: "acme", name: "linear", issuer: "https://linear.app")
      #=> {:ok, %Wardrik.OAuthApp{owner: "acme", name: "linear", ...}}

  When someone signs in with another owner's app, your authorizer decides whether to allow it,
  with the action `provider.use` on `{:provider, owner}`.
  """

  use Wardrik.Operations.Functions, prefix: "providers"
end
