defmodule Wardrik.AgentDirectory.Request do
  @moduledoc """
  The agent that a workflow's step names, and whose agent it is. `c:Wardrik.AgentDirectory.find/2`
  gets it and returns the agent's ID.

  The name comes from the `agent:` key of a workflow's step, and the owner is the workflow's
  owner. See [Run workflows](workflows.md).

      %Wardrik.AgentDirectory.Request{owner: "acme", name: "triager"}
  """

  @enforce_keys [:owner, :name]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{owner: String.t(), name: String.t()}
end
