defmodule Wardrik.Page do
  @moduledoc """
  A page of `events`, and `next`, where to read on from.

  `Wardrik.Agent.events/2` returns it. [Events](https://hexdocs.pm/wardrik/events.html) introduces
  events and cursors.
  """

  use Wardrik.Type,
    schema: ["events"],
    fields: [events: {"events", [Wardrik.Event]}, next: "next"]
end
