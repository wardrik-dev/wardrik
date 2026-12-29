defmodule Wardrik.Call do
  @moduledoc """
  A tool call that an agent is running now: its `id`, the tool's `name`, `elapsed_ms`, and the ID
  of the `run` it's part of.

  `Wardrik.Agent.calls/2` returns them. [Talk to agents](https://hexdocs.pm/wardrik/talking.html)
  introduces runs.
  """

  use Wardrik.Type,
    schema: ["calls", "properties", "calls", "items"],
    fields: [id: "id", name: "name", elapsed_ms: "elapsed_ms", run: "run"]
end
