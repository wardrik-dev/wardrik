defmodule WardrikDiscord.Messages do
  @moduledoc """
  Passes messages posted in Discord channels and threads, and direct messages to the bot, to
  `Wardrik.Chat.answer_inbound/2`, and reacts to them.

    * A message the agent takes gets 👀, then ✅ once it's answered.
    * A message the agent couldn't take gets a reply saying why.
    * When a message mentions the bot in a channel where no agent answers, the channel is bound
      to an agent first. `WardrikDiscord.Rooms` shows how. A mention of the role that Discord
      gives the bot in a server counts as a mention of the bot, because Discord offers both
      under the bot's name.
    * When someone uses Discord's Reply on a message that started a conversation, such as a
      notice, the reply goes to that conversation.

  Ignores other bots, the bot itself, system messages and messages with no text.
  """

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Rooms
  alias WardrikDiscord.Threads

  @posted [0, 19]
  @threads [10, 11, 12]

  @doc """
  Passes `message`, a `MESSAGE_CREATE` event, to the agent that answers it. See
  `WardrikDiscord.Dispatch.message/3` for `opts`.

  Returns `{:asked, {agent, conversation}}`, `:ignored`, or `{:error, message}` after replying
  with it.
  """
  @spec handle(Workspace.t(), map(), bot: String.t(), parent: {:ok, String.t() | nil} | :error) ::
          {:asked, {String.t(), String.t()}} | :ignored | {:error, String.t()}
  def handle(workspace, message, opts) do
    bot = Keyword.fetch!(opts, :bot)

    if posted?(message, bot) do
      workspace
      |> build_inbound(message, opts)
      |> answer(workspace, message, bot)
    else
      :ignored
    end
  end

  defp posted?(message, bot) do
    author = Map.get(message, "author", %{})

    content =
      message
      |> Map.get("content", "")
      |> String.trim()

    message["type"] in @posted and author["bot"] != true and author["id"] != bot and content != ""
  end

  defp build_inbound(workspace, message, opts) do
    bot = opts[:bot]
    {room, thread} = locate(workspace, message, opts[:parent])
    roles = find_roles(workspace, message, bot)

    inbound = %Inbound{
      room: room,
      thread: thread,
      id: message["id"],
      sender: Interaction.author(message),
      text: strip_mentions(message["content"], bot, roles),
      mentioned?: mentions?(message, bot) or roles != [],
      direct?: direct?(message)
    }

    follow_reply(workspace, inbound, message)
  end

  defp locate(_workspace, %{"channel_id" => place} = message, _parent)
       when not is_map_key(message, "guild_id"),
       do: {place, place}

  defp locate(_workspace, %{"channel_id" => place}, {:ok, nil}), do: {place, nil}
  defp locate(_workspace, %{"channel_id" => place}, {:ok, parent}), do: {parent, place}

  defp locate(workspace, %{"channel_id" => place}, :error) do
    case API.request_in(workspace, :get, "/channels/#{place}") do
      {:ok, %{"type" => type, "parent_id" => parent}} when type in @threads -> {parent, place}
      _room -> {place, nil}
    end
  end

  defp find_roles(
         workspace,
         %{"guild_id" => guild, "mention_roles" => [_role | _rest] = mentioned},
         bot
       ) do
    case API.request_in(workspace, :get, "/guilds/#{guild}/roles") do
      {:ok, roles} -> pick_roles(roles, mentioned, bot)
      {:error, _reason} -> []
    end
  end

  defp find_roles(_workspace, _message, _bot), do: []

  defp pick_roles(roles, mentioned, bot) do
    roles
    |> Enum.filter(&(&1["id"] in mentioned and get_in(&1, ["tags", "bot_id"]) == bot))
    |> Enum.map(& &1["id"])
  end

  defp strip_mentions(content, bot, roles) do
    stripped = String.replace(content, ~r/<@!?#{bot}>/, "")

    roles
    |> Enum.reduce(stripped, &String.replace(&2, "<@&#{&1}>", ""))
    |> String.trim()
  end

  defp mentions?(message, bot) do
    message
    |> Map.get("mentions", [])
    |> Enum.any?(&(&1["id"] == bot))
  end

  defp direct?(message), do: not Map.has_key?(message, "guild_id")

  defp follow_reply(workspace, %Inbound{thread: nil, room: room} = inbound, %{
         "message_reference" => %{"message_id" => replied}
       }) do
    case Wardrik.Chat.Rooms.get_thread(workspace, room: room, thread: replied) do
      nil -> inbound
      _thread -> %{inbound | thread: replied}
    end
  end

  defp follow_reply(_workspace, inbound, _message), do: inbound

  defp answer(inbound, workspace, message, bot) do
    case Wardrik.Chat.answer_inbound(workspace, inbound) do
      {:asked, conversation} ->
        react(workspace, :put, message["channel_id"], message["id"], "👀")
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
         %Inbound{mentioned?: true, direct?: false, room: room} = inbound,
         message,
         bot
       ) do
    if Wardrik.Chat.Rooms.get(workspace, room) == nil,
      do: join(workspace, inbound, message, bot),
      else: :ignored
  end

  defp bind(_workspace, _inbound, _message, _bot), do: :ignored

  defp join(workspace, inbound, message, bot) do
    shown = Wardrik.Chat.Rooms.join(workspace, inbound.room, inbound.sender)
    shown_message = Rooms.message(shown, workspace, bot)
    _posted = API.post_message(workspace, inbound.room, reply_to(shown_message, message))

    case shown do
      {:bound, _binding, _offer} -> answer(inbound, workspace, message, bot)
      _unbound -> :ignored
    end
  end

  @doc "Swaps 👀 for ✅ on the answered messages `ids` of `outbound`'s thread."
  @spec mark_answered(Workspace.t(), Outbound.t(), [String.t()]) :: :ok
  def mark_answered(workspace, outbound, ids) do
    for id <- ids do
      place = locate_message(outbound, id)
      react(workspace, :delete, place, id, "👀")
      react(workspace, :put, place, id, "✅")
    end

    :ok
  end

  @doc "Removes 👀 from the messages `ids` of `outbound`'s thread, when a run stops before answering."
  @spec mark_stopped(Workspace.t(), Outbound.t(), [String.t()]) :: :ok
  def mark_stopped(workspace, outbound, ids) do
    for id <- ids, do: react(workspace, :delete, locate_message(outbound, id), id, "👀")
    :ok
  end

  defp locate_message(%Outbound{room: room, thread: id}, id), do: room

  defp locate_message(%Outbound{room: room, thread: thread}, _id),
    do: Threads.locate(room, thread)

  defp react(workspace, method, place, id, emoji),
    do: API.react(workspace, method, place: place, id: id, emoji: emoji)

  defp say(workspace, message, text) do
    _said =
      API.post_message(workspace, message["channel_id"], reply_to(%{content: text}, message))

    :ok
  end

  defp reply_to(shown, %{"id" => id}),
    do: Map.put(shown, :message_reference, %{message_id: id, fail_if_not_exists: false})
end
