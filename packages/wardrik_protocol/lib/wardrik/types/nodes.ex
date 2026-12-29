defmodule Wardrik.Nodes do
  @moduledoc """
  The deployment's `nodes`, how many of the agents on them are `running`, `idle` or `parked`, and
  how many are `asleep`.

  `Wardrik.Deployment.nodes/1` returns it. [Tune the
  runtime](https://hexdocs.pm/wardrik/tuning.html) shows how agents spread over nodes.
  """

  use Wardrik.Type,
    schema: ["nodes"],
    fields: [
      nodes: {"nodes", [Wardrik.Node]},
      running: "running",
      idle: "idle",
      parked: "parked",
      asleep: "asleep"
    ]
end

defmodule Wardrik.Node do
  @moduledoc """
  One node of a deployment. `name` is the node's name, and `agents` is how many agents run on it.

  It's part of a `Wardrik.Nodes`. [Tune the runtime](https://hexdocs.pm/wardrik/tuning.html) shows
  how agents spread over nodes.
  """

  use Wardrik.Type,
    schema: ["nodes", "properties", "nodes", "items"],
    fields: [name: "name", agents: "agents"]
end
