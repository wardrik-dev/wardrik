defmodule WardrikTelegram.Bot do
  @moduledoc """
  The bot, as Telegram's `getMe` describes it.

    * `:id` - its user ID.
    * `:username` - its username, without the `@`.
    * `:reads_groups?` - whether it reads every message in its groups. A bot with Group Privacy on
      reads only commands, mentions and replies to its own messages, unless it's an admin.
  """

  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API

  @enforce_keys [:id, :username, :reads_groups?]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{id: String.t(), username: String.t(), reads_groups?: boolean()}

  @doc "Asks Telegram who `workspace`'s bot is."
  @spec fetch(Workspace.t()) :: {:ok, t()} | {:error, API.error()}
  def fetch(workspace) do
    with {:ok, me} <- API.request_in(workspace, "getMe", %{}), do: {:ok, build(me)}
  end

  @doc "Builds the bot from the result of `getMe`."
  @spec build(map()) :: t()
  def build(%{"id" => id, "username" => username} = me),
    do: %__MODULE__{
      id: to_string(id),
      username: username,
      reads_groups?: me["can_read_all_group_messages"] == true
    }
end
