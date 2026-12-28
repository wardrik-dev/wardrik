defmodule WardrikDaemon.HostOperations do
  @moduledoc """
  The daemon's operations that a suggestion's steps can name: `agents.create`, so an agent can
  suggest a new agent for an org or a person. Accepting the suggestion creates the agent for its
  owner, acting as the person who accepts it, when they may create agents for that owner.
  """

  @behaviour Wardrik.HostOperations

  alias WardrikDaemon.Allowed
  alias WardrikDaemon.Operations

  @checks %{"agents.create" => {"agent.create", :agents}}

  @impl true
  def input(id, _daemon) when is_map_key(@checks, id), do: Operations.get(id).input
  def input(_id, _daemon), do: nil

  @impl true
  def check(%{scope: scope, operation: id, input: %{"owner" => owner}}, daemon),
    do: Allowed.check_owned(daemon, scope, owner, Map.fetch!(@checks, id))

  @impl true
  def run(%{scope: scope, operation: id, input: input}, daemon) do
    daemon
    |> Operations.new(scope)
    |> Operations.run(id, input)
  end
end
