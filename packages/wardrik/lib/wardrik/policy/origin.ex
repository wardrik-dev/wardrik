defmodule Wardrik.Policy.Origin do
  @moduledoc """
  Where a tool call comes from: the call's ID, the agent and run that made it, and who it acts
  for. `Wardrik.Policy.explain/3` takes it as `:origin`, and app rules read it.

    * `:call` - the tool call's ID.
    * `:agent` - the agent's ID.
    * `:conversation` - the conversation's ID, or `nil` outside a conversation.
    * `:run` - the run's W3C trace ID, or `nil` without a trace.
    * `:principal` - who the call acts for, or `nil`. See `Wardrik.Context.acting_for/1`.
  """

  @enforce_keys [:call, :agent]
  defstruct [:call, :agent, :conversation, :run, :principal]

  @type t() :: %__MODULE__{
          call: String.t(),
          agent: String.t(),
          conversation: String.t() | nil,
          run: String.t() | nil,
          principal: Wardrik.Principal.t() | nil
        }
end
