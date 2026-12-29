defmodule Wardrik.Agents do
  @moduledoc """
  Operations on every agent the scope can see.

  A `Wardrik.Scope` says who is asking, and [Who may do
  what](https://hexdocs.pm/wardrik/access.html) decides which agents they see. For one agent, use
  `Wardrik.Agent`.

      Wardrik.Agents.list(scope, agents: ["agt_1"])
      #=> {:ok, [%Wardrik.Agent{id: "agt_1", conversation: nil, status: :idle, ...}]}
  """

  use Wardrik.Operations.Functions, prefix: "agents"
end
