defmodule Wardrik.NotifyTarget do
  @moduledoc """
  A place an owner's agents' notices go, never with its secret.

  `Wardrik.NotifyTargets` keeps them. An owner is a user, a team or anything else that your app
  names: see [Who may do what](https://hexdocs.pm/wardrik/access.html).

    * `:owner` - your app's name for who keeps it, or `"deployment"`.
    * `:name` - what agents' definitions route to.
    * `:source` - `:config` for one the deployment starts with, `:runtime` for one added since.
    * `:kind` - what sends its notices, `"webhook"` or `"room"`.
    * `:url` - where a webhook posts.
    * `:channel` and `:room` - where a room added since the deployment started is.
    * `:secret` - `%{"name" => name}`, the owner's secret that signs a webhook's notices.
  """

  use Wardrik.Type,
    schema: ["notify_target"],
    fields: [
      owner: "owner",
      name: "name",
      source: {"source", [:config, :runtime]},
      kind: "kind",
      url: "url",
      channel: "channel",
      room: "room",
      secret: "secret"
    ]
end
