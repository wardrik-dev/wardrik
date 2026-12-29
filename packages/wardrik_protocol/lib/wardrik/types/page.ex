defmodule Wardrik.Page do
  @moduledoc """
  One page of an agent's events. `events` holds the events, and `next` is the cursor that you pass
  to read the page after it.

  `Wardrik.Agent.events/2` returns it. [Events](https://hexdocs.pm/wardrik/events.html) introduces
  events and cursors.
  """

  use Wardrik.Type,
    schema: ["events"],
    fields: [events: {"events", [Wardrik.Event]}, next: "next"]
end
