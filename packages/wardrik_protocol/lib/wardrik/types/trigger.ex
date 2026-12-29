defmodule Wardrik.Trigger do
  @moduledoc """
  Asks an agent something without anyone typing.
  [Triggers](https://hexdocs.pm/wardrik/triggers.html) sets up a first one.

  A trigger fires:

    * on a schedule: `every`, a cron expression or interval, in `timezone`.
    * once: `at`, a time in `timezone`. It's removed after it runs.
    * when one of its `feed` URLs has new entries.
    * when a service sends its `webhook` a request.

  Each run asks the agent in `ask_in`, a conversation of the agent's, or in the agent's own
  conversation when it names none. With `history` `:clear`, each run asks in a new conversation
  of its own instead, so the run starts with no history.

  A paused trigger doesn't run. `paused` says when and why it was paused. A trigger with
  `max_failures` pauses itself after that many failed runs in a row.
  """

  use Wardrik.Type,
    schema: ["trigger_definition"],
    fields: [
      name: "name",
      every: "every",
      at: "at",
      timezone: "timezone",
      prompt: "prompt",
      prompt_file: "prompt_file",
      overlap: {"overlap", [:skip, :queue, :settle]},
      missed: {"missed", [:run_once, :skip]},
      jitter: "jitter",
      max_failures: "max_failures",
      feed: "feed",
      webhook: {"webhook", Wardrik.Trigger.Webhook},
      ask_in: "ask_in",
      history: {"history", [:keep, :clear]},
      next_at: {"next_at", :datetime},
      paused: {"paused", Wardrik.Trigger.Paused}
    ]
end

defmodule Wardrik.Trigger.Paused do
  @moduledoc """
  When a trigger was paused, and why. `reason` is `:requested` when someone paused it, or
  `:failures` when it reached its `max_failures`.

  It's part of a `Wardrik.Trigger`. [Triggers](https://hexdocs.pm/wardrik/triggers.html)
  introduces triggers.
  """

  use Wardrik.Type,
    schema: ["trigger_definition", "properties", "paused"],
    fields: [at: {"at", :datetime}, reason: {"reason", [:requested, :failures]}]
end

defmodule Wardrik.Trigger.Webhook do
  @moduledoc """
  A trigger's webhook. `secret` is a credential's name in the form `${NAME}`. `verify` is `:shared`,
  `:standard` or `:hmac`. With `:hmac`, `header` is the header that holds the signature, and
  `prefix` is the text before the signature in that header. `when` is an expression on `event`,
  the request's JSON body. The agent is asked only when the expression is true.

  It's part of a `Wardrik.Trigger`. [Triggers](https://hexdocs.pm/wardrik/triggers.html)
  introduces webhooks and their secrets.
  """

  use Wardrik.Type,
    schema: ["trigger_definition", "properties", "webhook"],
    fields: [
      secret: "secret",
      verify: {"verify", [:shared, :standard, :hmac]},
      header: "header",
      prefix: "prefix",
      when: "when"
    ]
end
