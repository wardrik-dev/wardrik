defmodule WardrikSlack.Dispatch do
  @moduledoc """
  Routes what Slack sends, over Socket Mode or HTTP, within the workspace it came from.

  | Slack sends                              | Handled by               |
  | ---------------------------------------- | ------------------------ |
  | a message                                | `WardrikSlack.Messages`  |
  | the Home tab opened                      | `WardrikSlack.Home`      |
  | the Messages tab opened, or Stop pressed | `WardrikSlack.Assistant` |
  | the bot joining or leaving a channel     | `WardrikSlack.Rooms`     |
  | a room's button or menu                  | `WardrikSlack.Rooms`     |
  | a waiting call's button                  | `WardrikSlack.Answers`   |
  | a reply's feedback button                | `WardrikSlack.Feedback`  |
  | a reply's next step                      | `WardrikSlack.NextSteps` |
  | a surface's button                       | `WardrikSlack.Clicks`    |
  | `app_uninstalled` or `tokens_revoked`    | forgets the workspace    |

  Anything from a workspace the channel isn't added to is logged and ignored.
  """

  alias Wardrik.Chat.Channel
  alias WardrikSlack.Answers
  alias WardrikSlack.Assistant
  alias WardrikSlack.Clicks
  alias WardrikSlack.Feedback
  alias WardrikSlack.Home
  alias WardrikSlack.Messages
  alias WardrikSlack.NextSteps
  alias WardrikSlack.Rooms

  require Logger

  @doc "Handles an `event_callback`."
  @spec event(Channel.t(), map()) :: term()
  def event(channel, %{"team_id" => team, "event" => %{"type" => type}})
      when type in ["app_uninstalled", "tokens_revoked"] do
    Wardrik.Chat.Channel.uninstall(channel, team)
  end

  def event(channel, %{"team_id" => team, "event" => %{"type" => type} = event} = callback) do
    handler = event_handler(type, event)
    within(channel, team, &handler.event(&1, event, bot(callback)))
  end

  def event(_channel, _callback), do: :ignored

  @doc "Handles a button press or a menu choice."
  @spec interactive(Channel.t(), map()) :: term()
  def interactive(
        channel,
        %{"team" => %{"id" => team}, "actions" => [%{"action_id" => action} | _rest]} = payload
      ) do
    handler = press_handler(action)
    within(channel, team, &handler.answer(&1, payload))
  end

  def interactive(_channel, _payload), do: :ignored

  defp event_handler("message", _event), do: Messages
  defp event_handler("app_home_opened", %{"tab" => "home"}), do: Home

  defp event_handler(type, _event)
       when type in ~w(app_home_opened agent_session_stopped assistant_thread_started),
       do: Assistant

  defp event_handler(_room_event, _event), do: Rooms

  defp press_handler("wardrik_room" <> _rest), do: Rooms
  defp press_handler("wardrik_feedback"), do: Feedback
  defp press_handler("wardrik_prompt:" <> _index), do: NextSteps
  defp press_handler("wardrik_a2ui" <> _rest), do: Clicks
  defp press_handler(_call_button), do: Answers

  defp bot(%{"authorizations" => [%{"user_id" => bot} | _rest]}), do: bot
  defp bot(_callback), do: nil

  defp within(channel, team, act) do
    case Wardrik.Chat.workspace(channel, team) do
      {:ok, workspace} ->
        act.(workspace)

      :error ->
        Logger.warning("#{channel.name} isn't added to the Slack workspace #{team}.")
        :ignored
    end
  end
end
