defmodule Wardrik.Deployment do
  @moduledoc """
  Shows how a running Wardrik is doing: its nodes, the agents on each node, and the memory that
  they use. It also reloads the agents' definitions. Use it for an admin page or a health check.

  A deployment is one running Wardrik, on one node or several. [Run
  Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) starts one, and [Tune the
  runtime](https://hexdocs.pm/wardrik/tuning.html) shows what to change when it's busy.

      Wardrik.Deployment.nodes(scope)
      #=> {:ok, %Wardrik.Nodes{nodes: [%Wardrik.Node{name: "wardrik@box1", agents: 12}], asleep: 40}}
  """

  use Wardrik.Operations.Functions, prefix: "deployment"
end
