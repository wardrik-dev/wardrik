defmodule Wardrik.Conversations do
  @moduledoc """
  Lists the conversations of the agents that the scope can see.

      Wardrik.Conversations.list(scope, agent: "assistant", limit: 20)
      #=> {:ok, [%Wardrik.Conversation{agent: "assistant", title: "Set up GitHub", ...}]}

  The list doesn't include an agent's main conversation. See `Wardrik.Conversation` for the fields
  of each conversation.
  """

  use Wardrik.Operations.Functions, prefix: "conversations"
end
