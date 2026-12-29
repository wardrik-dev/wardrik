defmodule Wardrik.Chat.Install do
  @moduledoc """
  Adding the chat app to a workspace, for `owner`. Passed to `c:Wardrik.Chat.install_url/2`
  and `c:Wardrik.Chat.complete_install/2`.

  `Wardrik.Channels` starts an installation from your app's pages, and [Chat apps](chat.md)
  introduces chat apps.

      %Wardrik.Chat.Install{owner: "acme", return_to: "/settings"}
      %Wardrik.Chat.Install{owner: "acme", query: conn.query_params}

  ## Fields

    * `:owner` - your app's name for who it's added for, such as `acme`.
    * `:return_to` - where they're sent once it's added.
    * `:query` - the query string the chat app redirected back with.
  """

  @enforce_keys [:owner]
  defstruct [:owner, :return_to, query: %{}]

  @type t() :: %__MODULE__{owner: String.t(), return_to: String.t() | nil, query: map()}
end
