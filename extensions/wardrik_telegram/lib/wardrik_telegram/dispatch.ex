defmodule WardrikTelegram.Dispatch do
  @moduledoc """
  Routes the updates that Telegram sends the bot, whether the bot asks for them or a relay passes
  them on.

  | Telegram sends                     | Handled by                   |
  | ---------------------------------- | ---------------------------- |
  | a message                          | `WardrikTelegram.Messages`   |
  | the bot joined or left a group     | `WardrikTelegram.Groups`     |
  | a group's button                   | `WardrikTelegram.Rooms`      |
  | a waiting call's button            | `WardrikTelegram.Answers`    |
  | a reply's feedback button          | `WardrikTelegram.Feedback`   |
  | a question button                  | `WardrikTelegram.NextSteps`  |
  """

  alias Wardrik.Chat.Channel
  alias WardrikTelegram.Answers
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Feedback
  alias WardrikTelegram.Groups
  alias WardrikTelegram.Messages
  alias WardrikTelegram.NextSteps
  alias WardrikTelegram.Rooms

  @doc "Returns the kinds of update that the bot takes, for `getUpdates` and `setWebhook`."
  @spec kinds() :: [String.t()]
  def kinds, do: ["message", "callback_query", "my_chat_member"]

  @doc "Handles `update` in a task of its own, so a failure ends with the update."
  @spec run(Channel.t(), map(), Bot.t()) :: :ok
  def run(channel, update, bot) do
    {:ok, _pid} =
      channel
      |> WardrikTelegram.tasks()
      |> Task.Supervisor.start_child(fn -> handle(channel, update, bot) end)

    :ok
  end

  defp handle(channel, update, bot) do
    {:ok, workspace} = WardrikTelegram.workspace(channel)
    route(workspace, update, bot)
  end

  defp route(workspace, %{"message" => message}, bot),
    do: Messages.handle(workspace, message, bot)

  defp route(workspace, %{"my_chat_member" => change}, bot),
    do: Groups.handle(workspace, change, bot)

  defp route(
         workspace,
         %{"callback_query" => %{"data" => data, "message" => _shown} = query},
         bot
       ),
       do: press(data, workspace, query, bot)

  defp route(_workspace, _update, _bot), do: :ignored

  defp press("wardrik_room_" <> _action, workspace, query, bot),
    do: Rooms.answer(workspace, query, bot)

  defp press("wardrik_feedback:" <> _rated, workspace, query, bot),
    do: Feedback.answer(workspace, query, bot)

  defp press("wardrik_prompt:" <> _key, workspace, query, bot),
    do: NextSteps.answer(workspace, query, bot)

  defp press("wardrik_" <> _call, workspace, query, bot),
    do: Answers.answer(workspace, query, bot)

  defp press(_unknown, _workspace, _query, _bot), do: :ignored
end
