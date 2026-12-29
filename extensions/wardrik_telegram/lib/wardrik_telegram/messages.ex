defmodule WardrikTelegram.Messages do
  @moduledoc """
  Passes messages sent to the bot, in private chats and in groups, to
  `Wardrik.Chat.answer_inbound/2`, and reacts to them.

    * A message the agent takes gets 👀, until it's answered.
    * A message the agent couldn't take gets a reply saying why.
    * In a group, a message is for the bot when it mentions the bot or replies to one of its
      messages. When no agent answers in the group yet, the group is bound to an agent first.
      `WardrikTelegram.Rooms` shows how.
    * A reply to a message that belongs to no conversation is sent with that message quoted.
    * The text under a photo or a file counts as the message. The bot doesn't read the photo or
      the file itself, and says so in a private chat when there is no text.

  Ignores other bots, admins who post anonymously, and service messages.
  """

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.Answers
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Commands
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Press
  alias WardrikTelegram.Rooms
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads

  @groups ["group", "supergroup"]
  @unread ~w(photo voice audio video video_note document sticker animation)

  @doc "Passes `message`, from an update that Telegram sent, to what answers it."
  @spec handle(Workspace.t(), map(), Bot.t()) :: term()
  def handle(_workspace, %{"from" => %{"is_bot" => true}}, _bot), do: :ignored

  def handle(workspace, %{"from" => _person, "text" => text} = message, bot),
    do: handle_text(workspace, message, text, bot)

  def handle(workspace, %{"from" => _person, "caption" => caption} = message, bot),
    do: handle_text(workspace, message, caption, bot)

  def handle(workspace, %{"chat" => %{"type" => "private"}} = message, _bot) do
    if Enum.any?(@unread, &is_map_key(message, &1)),
      do: say(workspace, message, "I can only read text."),
      else: :ignored
  end

  def handle(_workspace, _message, _bot), do: :ignored

  defp handle_text(workspace, message, text, bot) do
    with :none <- Answers.take_reply(workspace, message),
         :none <- Commands.answer(workspace, message, bot) do
      workspace
      |> build_inbound(message, text, bot)
      |> answer(workspace, message, bot)
    end
  end

  defp build_inbound(workspace, %{"chat" => %{"id" => chat, "type" => type}} = message, text, bot) do
    room = to_string(chat)

    follow_reply(
      %Inbound{
        room: room,
        thread: find_own_thread(type, room),
        id: to_string(message["message_id"]),
        sender: Press.member(message),
        text: strip_mentions(text, bot),
        mentioned?: mentions?(text, bot),
        direct?: type == "private"
      },
      workspace,
      message,
      bot
    )
  end

  defp find_own_thread("private", room), do: room
  defp find_own_thread(_group, _room), do: nil

  defp follow_reply(
         inbound,
         workspace,
         %{"reply_to_message" => %{"message_id" => id} = replied},
         bot
       ) do
    case Threads.find(workspace, inbound.room, to_string(id)) do
      {:ok, thread} -> %{inbound | thread: thread}
      :error -> quote_reply(inbound, replied, bot)
    end
  end

  defp follow_reply(inbound, _workspace, _message, _bot), do: inbound

  defp quote_reply(inbound, replied, bot) do
    to_bot? = to_string(get_in(replied, ["from", "id"])) == bot.id

    %{
      inbound
      | parent: replied["text"] || replied["caption"],
        mentioned?: inbound.mentioned? or to_bot?
    }
  end

  defp mentions?(text, bot) do
    bot
    |> build_mention()
    |> Regex.match?(text)
  end

  defp strip_mentions(text, bot) do
    mention = build_mention(bot)

    text
    |> String.replace(mention, "")
    |> String.trim()
  end

  defp build_mention(%Bot{username: username}),
    do: Regex.compile!("@#{Regex.escape(username)}\\b", "i")

  defp answer(inbound, workspace, message, bot) do
    case Wardrik.Chat.answer_inbound(workspace, inbound) do
      {:asked, conversation} ->
        thread = inbound.thread || inbound.id
        :ok = Threads.keep(workspace, inbound.id, room: inbound.room, thread: thread)
        :ok = API.react(workspace, ["👀"], room: inbound.room, id: inbound.id)
        {:asked, conversation}

      :ignored ->
        bind(workspace, inbound, message, bot)

      {:error, why} ->
        say(workspace, message, "⚠️ " <> why)
        {:error, why}
    end
  end

  defp bind(
         workspace,
         %Inbound{mentioned?: true, room: room} = inbound,
         %{"chat" => %{"type" => type}} = message,
         bot
       )
       when type in @groups do
    if Wardrik.Chat.Rooms.get(workspace, room) == nil,
      do: join(workspace, inbound, message, bot),
      else: :ignored
  end

  defp bind(_workspace, _inbound, _message, _bot), do: :ignored

  defp join(workspace, inbound, message, bot) do
    shown = Wardrik.Chat.Rooms.join(workspace, inbound.room, inbound.sender)

    placed =
      shown
      |> Rooms.message(workspace, bot)
      |> reply_to(message)

    _posted = API.request_in(workspace, "sendMessage", placed)

    case shown do
      {:bound, _binding, _offer} -> answer(inbound, workspace, message, bot)
      _unbound -> :ignored
    end
  end

  @doc "Removes 👀 from the messages `ids` of `outbound`'s conversation, once its run ended."
  @spec unmark(Workspace.t(), Outbound.t(), [String.t()]) :: :ok
  def unmark(workspace, %Outbound{room: room}, ids) do
    for id <- ids, do: API.react(workspace, [], room: room, id: id)
    :ok
  end

  @doc "Replies to `message` with `text`."
  @spec say(Workspace.t(), map(), String.t()) :: :ok
  def say(workspace, message, text) do
    placed =
      text
      |> Text.escape()
      |> Keyboard.message([])
      |> reply_to(message)

    _said = API.request_in(workspace, "sendMessage", placed)
    :ok
  end

  defp reply_to(shown, %{"chat" => %{"id" => room}, "message_id" => id}) do
    reply =
      id
      |> to_string()
      |> Threads.reply()

    Map.merge(shown, %{chat_id: to_string(room), reply_parameters: reply})
  end
end
