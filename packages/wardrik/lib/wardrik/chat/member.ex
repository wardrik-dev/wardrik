defmodule Wardrik.Chat.Member do
  @moduledoc """
  A person in a chat workspace. It has the chat app's `id` for them, the `name` that the app
  shows, and their `email` address if the app gave one.

  `Wardrik.Chat.Identities` says which user of your app a member is, and [Chat apps](chat.md)
  introduces members.

  The channel's `Wardrik.Chat.Identities` says who they are in your app.
  """

  @enforce_keys [:id]
  defstruct [:id, :name, :email]

  @type t() :: %__MODULE__{id: String.t(), name: String.t() | nil, email: String.t() | nil}
end
