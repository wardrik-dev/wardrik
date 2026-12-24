defmodule WardrikDiscord.Dispatch do
  @moduledoc """
  Routes what the gateway sends: messages, and presses of the buttons and menus the bot posted.

  | Discord sends                      | Handled by                  |
  | ---------------------------------- | --------------------------- |
  | a message                          | `WardrikDiscord.Messages`   |
  | a room's button or menu            | `WardrikDiscord.Rooms`      |
  | a waiting call's button, or a note | `WardrikDiscord.Answers`    |
  | a reply's feedback button          | `WardrikDiscord.Feedback`   |
  | a reply's question button          | `WardrikDiscord.NextSteps`  |
  | a surface's button, menu or form   | `WardrikDiscord.Clicks`     |
  """

  alias Wardrik.Chat.Channel
  alias WardrikDiscord.Answers
  alias WardrikDiscord.Clicks
  alias WardrikDiscord.Feedback
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Messages
  alias WardrikDiscord.NextSteps
  alias WardrikDiscord.Rooms

  @doc """
  Handles a `MESSAGE_CREATE` event. `:bot` is the bot's user ID. `:parent` is `{:ok, parent}` with
  the parent channel of the message's channel, `nil` for one that isn't a thread, or `:error` when
  the gateway hasn't heard of the channel.
  """
  @spec message(Channel.t(), map(), bot: String.t(), parent: {:ok, String.t() | nil} | :error) ::
          term()
  def message(channel, message, opts) do
    {:ok, workspace} = WardrikDiscord.workspace(channel)
    Messages.handle(workspace, message, opts)
  end

  @doc "Handles an `INTERACTION_CREATE` event: a press of a button or menu, or a submitted form."
  @spec interaction(Channel.t(), map(), bot: String.t()) :: term()
  def interaction(channel, %{"data" => %{"custom_id" => custom_id}} = interaction, opts) do
    {:ok, workspace} = WardrikDiscord.workspace(channel)
    handler = find_handler(custom_id)
    handler.answer(workspace, interaction, opts)
  end

  def interaction(_channel, _interaction, _opts), do: :ignored

  defp find_handler("wardrik_a2ui" <> _rest), do: Clicks
  defp find_handler("wardrik_room" <> _rest), do: Rooms
  defp find_handler("wardrik_feedback" <> _rest), do: Feedback
  defp find_handler("wardrik_prompt" <> _rest), do: NextSteps
  defp find_handler("wardrik_" <> _call), do: Answers
  defp find_handler(_unknown), do: Interaction
end
