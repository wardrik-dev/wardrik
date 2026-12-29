defmodule Wardrik.Resolver.Request do
  @moduledoc """
  The agent that Wardrik needs a user for. `c:Wardrik.Resolver.resolve/2` gets it.

  `Wardrik.Resolver` says when Wardrik asks, and [Connect agents to your
  users](users-and-agents.md) shows a resolver that reads it.

      %Wardrik.Resolver.Request{agent: "agt_01JF8", definition: %{"model" => "anthropic:claude-haiku-4-5"}}

  `definition` is `%{}` for an agent started without one.
  """

  @enforce_keys [:agent]
  defstruct [:agent, definition: %{}]

  @type t() :: %__MODULE__{agent: String.t(), definition: map()}
end
