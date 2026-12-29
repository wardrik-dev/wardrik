defmodule WardrikTelegram.Groups do
  @moduledoc """
  Welcomes a group that adds the bot, and forgets a group that removes it.

  Telegram sends a `my_chat_member` update each time the bot's place in a chat changes.
  """

  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Press

  @groups ["group", "supergroup"]
  @out ["left", "kicked"]

  @doc "Handles `change`, a `my_chat_member` update."
  @spec handle(Workspace.t(), map(), Bot.t()) :: :ok | :ignored
  def handle(
        workspace,
        %{
          "chat" => %{"id" => room, "type" => type},
          "old_chat_member" => %{"status" => before},
          "new_chat_member" => %{"status" => now}
        } = change,
        bot
      )
      when type in @groups do
    move(workspace, to_string(room), change, {before in @out, now in @out, bot})
  end

  def handle(_workspace, _change, _bot), do: :ignored

  defp move(workspace, room, _change, {true, false, bot}) do
    text =
      "👋 Hi! Mention me, such as <code>@#{bot.username} what can you do?</code>, and an agent " <>
        "answers. Reply to its messages to go on, without a mention."

    welcome =
      text
      |> Keyboard.message([])
      |> Map.put(:chat_id, room)

    _welcomed = API.request_in(workspace, "sendMessage", welcome)
    :ok
  end

  defp move(workspace, room, change, {false, true, _bot}),
    do: Wardrik.Chat.Rooms.leave(workspace, room, Press.member(change))

  defp move(_workspace, _room, _change, _stayed), do: :ignored
end
