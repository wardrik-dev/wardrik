defmodule Wardrik.Secrets do
  @moduledoc """
  Saves secrets that agents' tools and triggers need, such as a team's API key for its CRM.
  Wardrik encrypts each secret, and no function returns its value.

  It works like the secrets on a hosting service's settings page: people can add, replace and
  remove a secret, and see its name, but nobody can read it back. Tools and triggers refer to a
  secret by its name.

  Wardrik keeps the secrets in its vault.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) turns the vault on. The owner in each
  call is a user, a team or anything else that your app names. [Who may do
  what](https://hexdocs.pm/wardrik/access.html) introduces owners.

      Wardrik.Secrets.put(scope, owner: "acme", name: "CRM_KEY", value: "s3cret", purpose: "header")
      Wardrik.Secrets.list(scope, "acme")
      #=> {:ok, [%Wardrik.SealedSecret{name: "CRM_KEY", purpose: :header}]}

  Your authorizer decides who may add, list and remove an owner's secrets, on the resource
  `{:secret, owner}`.
  """

  use Wardrik.Operations.Functions, prefix: "secrets"
end
