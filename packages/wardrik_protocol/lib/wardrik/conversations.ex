defmodule Wardrik.Conversations do
  @moduledoc """
  Lists the conversations that a user can see, across all of their agents. Use it for a list of
  past chats, such as the one beside a chat window.

  A conversation is a separate thread of messages with one agent. The agent remembers what was
  said in it, and keeps it apart from its other conversations. [Talk to
  agents](https://hexdocs.pm/wardrik/talking.html) starts one.

      Wardrik.Conversations.list(scope, agent: "assistant", limit: 20)
      #=> {:ok, [%Wardrik.Conversation{agent: "assistant", title: "Set up GitHub", ...}]}

  The list doesn't include an agent's main conversation. See `Wardrik.Conversation` for the fields
  of each conversation.
  """

  use Wardrik.Operations.Functions, prefix: "conversations"
end
