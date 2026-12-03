defmodule Wardrik.Chat.Thread do
  @moduledoc """
  A thread an agent answers in, as `Wardrik.Chat.Rooms.get_thread/2` returns it.

    * `:agent` - the agent that answers replies in it: the one that posted the notice it's under,
      or that answered it last. `nil` for a thread started before agents were kept, which the
      room's agent answers.
    * `:notice` - the notice it's under, until someone replies, so the reply is asked with it
      quoted: the notice's agent `:name`, its `:conversation`, and its `:text` in plain words.
      `nil` otherwise.
  """

  defstruct [:agent, :notice]

  @type notice() :: %{
          name: String.t() | nil,
          conversation: String.t() | nil,
          text: String.t()
        }

  @type t() :: %__MODULE__{agent: String.t() | nil, notice: notice() | nil}
end
