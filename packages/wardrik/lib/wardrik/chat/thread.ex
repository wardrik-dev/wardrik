defmodule Wardrik.Chat.Thread do
  @moduledoc """
  A thread in a room, and the agent that answers replies in it. `Wardrik.Chat.Rooms.get_thread/2`
  returns it.

  [Chat apps](chat.md) introduces rooms and threads.

    * `:agent` - the agent that answers replies in the thread. It's the agent that posted the
      notice the thread starts with, or the agent that answered the thread last. It's `nil` for a
      thread an earlier release kept; the room's agent answers those.
    * `:notice` - the notice the thread starts with, kept until the first reply. That reply is
      sent with the notice quoted. It holds the agent's `:name`, the notice's `:conversation`,
      and the notice's `:text`. It's `nil` for other threads.
  """

  defstruct [:agent, :notice]

  @type notice() :: %{
          name: String.t() | nil,
          conversation: String.t() | nil,
          text: String.t()
        }

  @type t() :: %__MODULE__{agent: String.t() | nil, notice: notice() | nil}
end
