defmodule WardrikTelegram.Commands do
  @moduledoc """
  Answers the bot's commands.

  | Command           | Does                                                                |
  | ----------------- | ------------------------------------------------------------------- |
  | `/start`, `/help` | says what the bot does, and suggests questions in a private chat    |
  | `/stop`           | stops what the agent is doing, in a private chat or in reply to it  |

  `/start` and `/help` also tell someone the agents don't know their Telegram user ID, which an
  admin needs to add them.

  Any other command goes to the agent as a message. A command that names another bot, such as
  `/help@other_bot`, is left to that bot.
  """

  alias Wardrik.Chat
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Messages
  alias WardrikTelegram.NextSteps
  alias WardrikTelegram.Press
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads

  @command ~r/\A\/([a-z0-9_]+)(?:@([a-z0-9_]+))?(?:\s|\z)/i

  @listed [
    %{command: "help", description: "Say what this bot does"},
    %{command: "stop", description: "Stop what the agent is doing"}
  ]

  @welcome """
  👋 Hi! I bring your agents to Telegram. Here's what you can do:

  • <b>Send me a message</b> here to talk one to one.
  • <b>Add me to a group</b> and mention me there. The first mention picks the agent that answers \
  in the group. Reply to its messages to go on, without a mention.
  • <b>Approve or deny</b> what an agent asks to do: it asks with buttons.
  • <b>/stop</b> stops what the agent is doing.\
  """

  @doc "Tells Telegram which commands to list in the bot's menu."
  @spec register(Workspace.t()) :: :ok | {:error, API.error()}
  def register(workspace) do
    with {:ok, _set} <- API.request_in(workspace, "setMyCommands", %{commands: @listed}), do: :ok
  end

  @doc """
  Answers `message` when it's one of the bot's commands. Returns `:none` when it isn't, and
  `:ignored` when it's another bot's.
  """
  @spec answer(Workspace.t(), map(), Bot.t()) :: :ok | :none | :ignored
  def answer(workspace, %{"text" => "/" <> _command = text} = message, bot) do
    case Regex.run(@command, text, capture: :all_but_first) do
      [command, named] -> run_named(workspace, String.downcase(command), message, {named, bot})
      [command] -> run(workspace, String.downcase(command), message)
      nil -> :none
    end
  end

  def answer(_workspace, _message, _bot), do: :none

  defp run_named(workspace, command, message, {named, bot}) do
    if String.downcase(named) == String.downcase(bot.username),
      do: run(workspace, command, message),
      else: :ignored
  end

  defp run(workspace, command, message) when command in ["start", "help"] do
    %{"chat" => %{"id" => chat, "type" => type}} = message
    member = Press.member(message)
    room = to_string(chat)

    placed =
      workspace
      |> welcome(member, type, room)
      |> Map.put(:chat_id, room)

    _said = API.request_in(workspace, "sendMessage", placed)
    :ok
  end

  defp run(workspace, "stop", %{"chat" => %{"id" => chat}} = message) do
    member = Press.member(message)
    room = to_string(chat)

    case find_thread(workspace, message, room) do
      {:ok, thread} ->
        said =
          workspace
          |> Chat.stop(member, room: room, thread: thread)
          |> describe_stop()

        Messages.say(workspace, message, said)

      :error ->
        Messages.say(workspace, message, "Reply to one of the agent's messages with /stop.")
    end
  end

  defp run(_workspace, _command, _message), do: :none

  defp welcome(workspace, member, type, room) do
    case Workspace.identify(workspace, member) do
      {:ok, _principal} ->
        rows = suggest(type, workspace, member, room)
        Keyboard.message(@welcome, rows)

      {:error, why} ->
        member
        |> describe_stranger(why)
        |> Keyboard.message([])
    end
  end

  defp suggest("private", workspace, member, room) do
    prompts = Chat.suggest_prompts(workspace, member)
    NextSteps.rows(workspace, prompts, room: room, thread: room)
  end

  defp suggest(_group, _workspace, _member, _room), do: []

  defp describe_stranger(member, why),
    do: "👋 Hi! #{Text.escape(why)}\n\nYour Telegram user ID is #{Text.code(member.id)}."

  defp find_thread(workspace, %{"reply_to_message" => %{"message_id" => id}} = message, room) do
    with :error <- Threads.find(workspace, room, to_string(id)),
         do: find_private(message, room)
  end

  defp find_thread(_workspace, message, room), do: find_private(message, room)

  defp find_private(%{"chat" => %{"type" => "private"}}, room), do: {:ok, room}
  defp find_private(_message, _room), do: :error

  defp describe_stop(:ok), do: "Stopped."
  defp describe_stop(:not_running), do: "Nothing is running."
  defp describe_stop({:error, why}), do: "⚠️ " <> why
end
