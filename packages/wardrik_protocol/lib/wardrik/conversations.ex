defmodule Wardrik.Conversations do
  @moduledoc """
  Lists the conversations of the agents that the scope can see.

  A conversation is a separate thread of messages with one agent. [Talk to
  agents](https://hexdocs.pm/wardrik/talking.html) introduces them.

      Wardrik.Conversations.list(scope, agent: "assistant", limit: 20)
      #=> {:ok, [%Wardrik.Conversation{agent: "assistant", title: "Set up GitHub", ...}]}

  The list doesn't include an agent's main conversation. See `Wardrik.Conversation` for the fields
  of each conversation.
  """

  use Wardrik.Operations.Functions, prefix: "conversations"
end
