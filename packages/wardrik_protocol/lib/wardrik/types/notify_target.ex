defmodule Wardrik.NotifyTarget do
  @moduledoc """
  Describes a place that agents' notices are sent to, such as a webhook's URL or a room in a chat
  app. The struct holds the name of the secret that signs the notices, and never its value.

  `Wardrik.NotifyTargets` lists and saves them, and `Wardrik.Notice` describes what is sent. An
  owner is a user, a team or anything else that your app names: see [Who may do
  what](https://hexdocs.pm/wardrik/access.html).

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
