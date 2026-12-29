defmodule Wardrik.Operations.Conversations.Record do
  @moduledoc """
  The record of one conversation. See `Wardrik.Operations.Conversations`.

  [Talk to agents](talking.md) introduces conversations.

    * `:agent` - the ID of the agent that the conversation belongs to.
    * `:id` - the conversation's ID.
    * `:title` - the start of the conversation's first message.
    * `:started_at` - the time the first message arrived.
    * `:last_message_at` - the time the latest message arrived.
    * `:sender` - the person who sent the first message, in the event's encoding. `nil` when
      Wardrik doesn't know the sender.
    * `:via` - what sent the first message for its sender, in the event's encoding. `nil` when the
      sender sent the message directly.
    * `:trigger` - the name of the trigger that sent the first message. `nil` when no trigger
      sent it.
    * `:access` - who reads the conversation. `Wardrik.Operations.Conversations.Access`
      describes the values.
  """

  alias Wardrik.Operations.Conversations.Access

  @enforce_keys [:agent, :id, :title, :started_at, :last_message_at, :access]
  defstruct [:agent, :id, :title, :started_at, :last_message_at, :sender, :via, :trigger, :access]

  @type t() :: %__MODULE__{
          agent: String.t(),
          id: String.t(),
          title: String.t(),
          started_at: DateTime.t(),
          last_message_at: DateTime.t(),
          sender: map() | nil,
          via: map() | nil,
          trigger: String.t() | nil,
          access: Access.t()
        }
end
