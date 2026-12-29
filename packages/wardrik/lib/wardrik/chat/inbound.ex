defmodule Wardrik.Chat.Inbound do
  @moduledoc """
  A message someone posted in a room. Adapters pass it to `Wardrik.Chat.answer_inbound/2`.

  `Wardrik.Chat` describes adapters, and [Chat apps](chat.md) introduces rooms.

    * `:room` - the room it was posted in.
    * `:thread` - the thread it replies in, or `nil` if it starts one.
    * `:parent` - the text of the message the thread starts with, if the chat app sends it. The
      agent gets it quoted above the message. A thread that starts with a notice the adapter
      posted doesn't need it: see `Wardrik.Chat.Rooms.start/2`. `nil` unless set.
    * `:id` - unique in its room. A message passed twice is answered once.
    * `:sender` - a `Wardrik.Chat.Member`.
    * `:text` - the text, without any mention of the bot.
    * `:mentioned?` - whether it mentioned the bot. `false` unless set.
    * `:direct?` - whether it was sent to the bot directly in a direct message. The channel's
      `:agents` chooses the agent that answers it. `false` unless set.
    * `:action` - for a click on a surface that the agent showed, the A2UI `action` it sent. The
      agent gets the action in place of `:text`, in the shape that `agent.ask` gives it. `nil` unless
      set.
    * `:data_model` - with `:action`, the surface's data model, when the surface asks to send it.
      `nil` unless set.
  """

  @enforce_keys [:room, :id, :sender, :text]
  defstruct [
    :room,
    :thread,
    :parent,
    :id,
    :sender,
    :text,
    :action,
    :data_model,
    mentioned?: false,
    direct?: false
  ]

  @type t() :: %__MODULE__{
          room: String.t(),
          thread: String.t() | nil,
          parent: String.t() | nil,
          id: String.t(),
          sender: Wardrik.Chat.Member.t(),
          text: String.t(),
          action: map() | nil,
          data_model: map() | nil,
          mentioned?: boolean(),
          direct?: boolean()
        }
end
