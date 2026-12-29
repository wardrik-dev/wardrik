defmodule Wardrik.Message do
  @moduledoc """
  A message that was sent to an agent. `id` is the message's ID. `cursor` is the place in the
  agent's events to read on from, because the answer comes after it.

  `Wardrik.Agent.ask/4` returns it. [Talk to agents](https://hexdocs.pm/wardrik/talking.html)
  shows how to read the answer.
  """

  use Wardrik.Type,
    schema: ["asked", "properties", "message"],
    fields: [id: "id", cursor: "cursor"]
end
