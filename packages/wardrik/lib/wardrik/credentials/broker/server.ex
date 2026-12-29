defmodule Wardrik.Credentials.Broker.Server do
  @moduledoc """
  An MCP server that the credential broker lists. See `Wardrik.Credentials.Broker.list_servers/1`.

  [Credentials](credentials.md) introduces the broker, and [MCP servers](servers.md) introduces
  MCP servers.

    * `name` is the server's name, such as `gmail_work`.
    * `credential` is the credential that the broker answers for the server.
    * `url` is where agents reach the server. It is `nil` when the broker gives the URL with each
      credential.
    * `trusted` is `true` when agents trust what the server's tools return.
  """

  @enforce_keys [:name, :credential, :url, :trusted]
  defstruct [:name, :credential, :url, :trusted]

  @type t() :: %__MODULE__{
          name: String.t(),
          credential: String.t(),
          url: String.t() | nil,
          trusted: boolean()
        }
end
