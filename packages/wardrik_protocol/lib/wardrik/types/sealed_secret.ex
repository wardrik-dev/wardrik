defmodule Wardrik.SealedSecret do
  @moduledoc """
  Describes a saved secret: its name and what it's for. The struct never holds the secret's value.

  `Wardrik.Secrets.list/2` returns them.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) introduces the vault that seals them.

    * `:name` - its name, such as `CRM_KEY`.
    * `:purpose` - what it's read for: `:api_key`, `:client_secret`, `:header` or
      `:signing_secret` for one the owner sealed, `:grant` for an account they connected,
      `:token` for a chat app's install, or `:secret` for one sealed with no purpose.
  """

  use Wardrik.Type,
    schema: ["secrets", "properties", "secrets", "items"],
    fields: [
      name: "name",
      purpose:
        {"purpose", [:api_key, :client_secret, :header, :signing_secret, :grant, :token, :secret]}
    ]
end
