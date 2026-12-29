defmodule Wardrik.Server.Follow do
  @moduledoc """
  A message to send to an agent, whose answer the caller then follows. `c:Wardrik.Server.follow/2`
  sends `input` to `agent`, or to its `conversation`, in `scope`.

  `Wardrik.Server` is what runs operations.
  [Operations](https://hexdocs.pm/wardrik/operations.html) introduces them.

      %Wardrik.Server.Follow{scope: scope, agent: "agt_1", input: "What's on fire?"}
  """

  @enforce_keys [:scope, :agent, :input]
  defstruct [:scope, :agent, :input, conversation: nil]

  @type t() :: %__MODULE__{
          scope: Wardrik.Scope.t(),
          agent: String.t() | struct(),
          conversation: String.t() | nil,
          input: term()
        }
end
