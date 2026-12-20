defmodule Wardrik.Operations.Conversations.Record do
  @moduledoc """
  The record of one conversation. See `Wardrik.Operations.Conversations`.

    * `:agent` - the ID of the agent that the conversation belongs to.
    * `:id` - the conversation's ID.
    * `:title` - the start of the conversation's first message.
    * `:started_at` - the time the first message arrived.
    * `:last_message_at` - the time the latest message arrived.
    * `:sender` - the person who sent the first message, as the event encodes it. `nil` when
      Wardrik doesn't know the sender.
    * `:via` - what sent the first message for its sender, as the event encodes it. `nil` when the
      sender sent the message directly.
    * `:trigger` - the name of the trigger that sent the first message. `nil` when no trigger
      sent it.
  """

  @enforce_keys [:agent, :id, :title, :started_at, :last_message_at]
  defstruct [:agent, :id, :title, :started_at, :last_message_at, :sender, :via, :trigger]

  @type t() :: %__MODULE__{
          agent: String.t(),
          id: String.t(),
          title: String.t(),
          started_at: DateTime.t(),
          last_message_at: DateTime.t(),
          sender: map() | nil,
          via: map() | nil,
          trigger: String.t() | nil
        }
end
