defmodule Wardrik.Channel.Notification do
  @moduledoc """
  A notice to post in a chat room. `c:Wardrik.Channel.notify/2` gets the `notice`, and the `room`
  of the `workspace` to post it in.

  [Chat apps](https://hexdocs.pm/wardrik/chat.html) introduces rooms and chat apps.

      %Wardrik.Channel.Notification{workspace: "T0123", room: "#ops", notice: notice}

  `workspace` is the one the agent's resolver gives for the channel. See `Wardrik.Resolved`.
  """

  @enforce_keys [:workspace, :room, :notice]
  defstruct [:workspace, :room, :notice]

  @type t() :: %__MODULE__{workspace: String.t(), room: String.t(), notice: Wardrik.Notice.t()}
end
