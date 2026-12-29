defmodule Wardrik.Message do
  @moduledoc """
  A message sent to an agent: its `id`, and the `cursor` its answer comes after.

  `Wardrik.Agent.ask/4` returns it. [Talk to agents](https://hexdocs.pm/wardrik/talking.html)
  shows how to read the answer.
  """

  use Wardrik.Type,
    schema: ["asked", "properties", "message"],
    fields: [id: "id", cursor: "cursor"]
end
