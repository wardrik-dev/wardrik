defmodule Wardrik.AgentDirectory.Request do
  @moduledoc """
  What `c:Wardrik.AgentDirectory.find/2` looks for: the agent that `owner` calls `name`.

      %Wardrik.AgentDirectory.Request{owner: "acme", name: "triager"}
  """

  @enforce_keys [:owner, :name]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{owner: String.t(), name: String.t()}
end
