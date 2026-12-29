defmodule Wardrik.Deployment do
  @moduledoc """
  Operations on the deployment: listing its nodes, reading their resource use, and reloading
  every agent's definition.

  A deployment is one running Wardrik, on one node or several. [Run
  Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) introduces it.

      Wardrik.Deployment.nodes(scope)
      #=> {:ok, %Wardrik.Nodes{nodes: [%Wardrik.Node{name: "wardrik@box1", agents: 12}], asleep: 40}}
  """

  use Wardrik.Operations.Functions, prefix: "deployment"
end
