defmodule Wardrik.Conversation do
  @moduledoc """
  A conversation of an agent, other than the agent's main conversation. Each conversation has its
  own message history, a title, and the sender of its first message.

  `Wardrik.Conversations.list/2` returns them. [Talk to
  agents](https://hexdocs.pm/wardrik/talking.html) introduces conversations.

  A conversation is private when a person starts it directly, through an app that acts for them,
  or by a direct message on a channel. Only its participants read a private conversation. Others
  who may read the agent see that it exists, its status and its runs, but not its title or its
  messages. Any other conversation is shared with everyone who may read the agent.

      Wardrik.Conversations.list(scope, agent: "assistant")
      #=> {:ok, [%Wardrik.Conversation{agent: "assistant", id: "conv_4fq2m8x1k9d3t7wz", title: "Set up GitHub", ...}]}

    * `:agent` - the ID of the agent that the conversation belongs to.
    * `:id` - the conversation's ID. `new_id/0` returns an ID for a new conversation.
    * `:title` - the start of the conversation's first message. `nil` when the conversation is
      private and the caller isn't one of its participants.
    * `:started_at` - the time the first message arrived.
    * `:last_message_at` - the time the latest message arrived.
    * `:sender` - the person who sent the first message, in the form `%{"id" => id}`. `nil`
      when Wardrik doesn't know the sender.
    * `:via` - what sent the first message for its sender, such as `%{"channel" => "slack"}`.
      `nil` when the sender sent the message directly.
    * `:trigger` - the name of the trigger that sent the first message. `nil` when no trigger
      sent it.
    * `:participants` - the IDs of the people a private conversation belongs to. `nil` when the
      conversation is shared.
    * `:status` - `:idle`, `:running`, `:parked`, `:asleep` or `:unreadable`.
    * `:waiting` - the number of calls in the conversation that are waiting for a person.
  """

  use Wardrik.Type,
    schema: ["conversation"],
    fields: [
      agent: "agent",
      id: "id",
      title: "title",
      started_at: {"started_at", :datetime},
      last_message_at: {"last_message_at", :datetime},
      sender: "sender",
      via: "via",
      trigger: "trigger",
      participants: "participants",
      status: {"status", [:idle, :running, :parked, :asleep, :unreadable]},
      waiting: "waiting"
    ]

  @doc """
  Returns an ID for a new conversation: `conv_` followed by 16 random characters. To start the
  conversation, send its first message with this ID.
  """
  @spec new_id() :: String.t()
  def new_id do
    random =
      10
      |> :crypto.strong_rand_bytes()
      |> Base.encode32(case: :lower, padding: false)

    "conv_" <> random
  end
end
