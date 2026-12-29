defmodule Wardrik.Agents do
  @moduledoc """
  Lists the agents that a user can see, and changes several agents in one call. Use it for the
  page of your app that shows a user their agents.

  It works like the index action of a controller, which lists only the records that the signed-in
  user may see. The `Wardrik.Scope` says who the user is, and your authorizer decides which agents
  they see: see [Who may do what](https://hexdocs.pm/wardrik/access.html). To work with one agent,
  use `Wardrik.Agent`.

      Wardrik.Agents.list(scope, agents: ["agt_1"])
      #=> {:ok, [%Wardrik.Agent{id: "agt_1", conversation: nil, status: :idle, ...}]}
  """

  use Wardrik.Operations.Functions, prefix: "agents"
end
