defmodule Wardrik.Chat.Agents.Request do
  @moduledoc """
  Describes the room that `c:Wardrik.Chat.Agents.find_agent/2` chooses an agent for.

  [Chat apps](chat.md) introduces rooms and channels.

      %Wardrik.Chat.Agents.Request{
        channel: "slack",
        workspace: "T0123",
        room: "C024BE91L",
        direct?: false,
        principal: %Wardrik.Principal{id: "acme/@maria"}
      }

    * `:channel` - the channel's name.
    * `:workspace` - the workspace's ID in the chat app.
    * `:room` - the room's ID in the chat app.
    * `:direct?` - whether the room is a member's direct messages with the bot.
    * `:principal` - the member that `Wardrik.Chat.Identities` identified. It's `nil` when
      the bot joins a room and the chat app doesn't say who invited the bot.
  """

  @enforce_keys [:channel, :workspace, :room, :direct?, :principal]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          channel: String.t(),
          workspace: String.t(),
          room: String.t(),
          direct?: boolean(),
          principal: Wardrik.Principal.t() | nil
        }
end
