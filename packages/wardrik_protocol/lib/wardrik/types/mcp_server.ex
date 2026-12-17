defmodule Wardrik.MCPServer do
  @moduledoc """
  An MCP server an owner keeps, never with its headers.

    * `:owner` - who keeps it, as your app names them, or `"deployment"`.
    * `:name` - what its agents call it: its tools are `name__tool`.
    * `:source` - `:config` for one the deployment starts with, `:runtime` for one added since.
    * `:url` - its URL, or `nil` for a command the deployment starts.
    * `:auth` - how its agents sign in to it: `:oauth`, `:secret`, `:broker` or `:none`.
    * `:settings` - for one saved at runtime, what it was saved with, as `servers.put` takes it,
      with string keys.
  """

  use Wardrik.Type,
    schema: ["server"],
    fields: [
      owner: "owner",
      name: "name",
      source: {"source", [:config, :runtime]},
      url: "url",
      auth: {"auth", [:oauth, :secret, :broker, :none]},
      settings: "settings"
    ]
end
