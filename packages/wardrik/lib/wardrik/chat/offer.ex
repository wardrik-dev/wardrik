defmodule Wardrik.Chat.Offer do
  @moduledoc """
  An agent that may answer in a channel's rooms, with its name and description.

  `Wardrik.Chat.Rooms` lists them so that someone in the room can pick one. [Chat apps](chat.md)
  introduces rooms and channels.
  """

  @enforce_keys [:agent]
  defstruct [:agent, :name, :description]

  @type t() :: %__MODULE__{
          agent: String.t(),
          name: String.t() | nil,
          description: String.t() | nil
        }
end
