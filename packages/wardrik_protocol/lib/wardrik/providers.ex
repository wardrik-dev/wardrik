defmodule Wardrik.Providers do
  @moduledoc """
  Operations on the OAuth apps an owner keeps, for people to connect accounts with.

  An OAuth app is a registration with a service, such as a client ID and secret.
  `Wardrik.Connections` signs a person in with one.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) introduces sign-in.

      Wardrik.Providers.put(scope, owner: "acme", name: "linear", issuer: "https://linear.app")
      #=> {:ok, %Wardrik.OAuthApp{owner: "acme", name: "linear", ...}}

  A sign-in names one app by its owner and name. Using another owner's is `provider.use` on
  `{:provider, owner}`. Your authorizer decides whether to allow it.
  """

  use Wardrik.Operations.Functions, prefix: "providers"
end
