defmodule WardrikTelegram.Threads do
  @moduledoc """
  Keeps conversations apart in a chat, and posts in them.

  Telegram's groups have no threads, so a conversation there is a chain of replies:

    * A conversation in a group is named after the message that started it.
    * The bot's posts reply to a message of the conversation. The channel's store keeps which
      conversation each of them belongs to, so a reply to any of them carries on with it.
    * A private chat with the bot is one conversation, named after the chat. The exception is a
      notice posted there: replies to the notice are a conversation of their own.
  """

  alias Wardrik.Chat.Rooms
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Text

  @longest_rich 30_000
  @longest_plain 3_000

  @doc """
  Returns the conversation that message `id` of `room` belongs to, or `:error` when it belongs to
  none that the bot knows.
  """
  @spec find(Workspace.t(), String.t(), String.t()) :: {:ok, String.t()} | :error
  def find(%Workspace{channel: channel} = workspace, room, id) do
    case Wardrik.Store.get(channel.store, build_key(workspace, room, id)) do
      %{"thread" => thread} -> {:ok, thread}
      nil -> find_started(workspace, room, id)
    end
  end

  defp find_started(workspace, room, id) do
    if Rooms.started?(workspace, room: room, thread: id), do: {:ok, id}, else: :error
  end

  @doc """
  Keeps that message `id` of `:room` belongs to `:thread`. A private chat's own conversation needs
  no record, because everything there belongs to it.
  """
  @spec keep(Workspace.t(), String.t(), room: String.t(), thread: String.t()) :: :ok
  def keep(workspace, id, opts),
    do: put(workspace, id, Keyword.fetch!(opts, :room), Keyword.fetch!(opts, :thread))

  defp put(_workspace, _id, room, room), do: :ok

  defp put(%Workspace{channel: channel} = workspace, id, room, thread) do
    key = build_key(workspace, room, id)
    {:ok, _vsn} = Wardrik.Store.put(channel.store, key, %{"thread" => thread})
    :ok
  end

  defp build_key(%Workspace{channel: channel, installation: installation}, room, id),
    do: Enum.join(["posts", channel.name, installation.workspace, room, id], "/")

  @doc """
  Posts `message` in `:thread` of `:room`. Returns the ID of the message posted.

    * `:room` - the chat's ID. Required.
    * `:thread` - the conversation. Required.
    * `:reply_to` - the ID of the message to reply to. The conversation's first unless set.
  """
  @spec post(Workspace.t(), map(),
          room: String.t(),
          thread: String.t(),
          reply_to: String.t()
        ) :: {:ok, String.t()} | {:error, API.error()}
  def post(workspace, message, opts), do: send_message(workspace, "sendMessage", message, opts)

  defp send_message(workspace, method, message, opts) do
    room = Keyword.fetch!(opts, :room)
    thread = Keyword.fetch!(opts, :thread)
    placed = Map.merge(message, place(room, thread, Keyword.get(opts, :reply_to, thread)))

    with {:ok, %{"message_id" => id}} <- API.request_in(workspace, method, placed) do
      posted = to_string(id)
      :ok = keep(workspace, posted, room: room, thread: thread)
      {:ok, posted}
    end
  end

  defp place(room, room, _reply_to), do: %{chat_id: room}

  defp place(room, _thread, reply_to), do: %{chat_id: room, reply_parameters: reply(reply_to)}

  @doc "Returns the parameters that make a post a reply to message `id`, if the message still exists."
  @spec reply(String.t()) :: map()
  def reply(id), do: %{message_id: String.to_integer(id), allow_sending_without_reply: true}

  @doc """
  Posts an agent's `markdown`, with `:rows` of buttons under its end. Takes the options of
  `post/3` too.

  Markdown that Telegram refuses, such as a table that's too wide, is posted as plain text.
  """
  @spec post_markdown(Workspace.t(), String.t(), keyword()) :: :ok | {:error, API.error()}
  def post_markdown(workspace, markdown, opts) do
    {rows, opts} = Keyword.pop!(opts, :rows)

    markdown
    |> Text.keep_text()
    |> Text.split(@longest_rich)
    |> post_parts(rows, &post_rich(workspace, &1, &2, opts))
  end

  defp post_rich(workspace, markdown, rows, opts) do
    message = %{rich_message: %{markdown: markdown}, reply_markup: Keyboard.markup(rows)}

    case send_message(workspace, "sendRichMessage", message, opts) do
      {:ok, _posted} -> :ok
      {:error, {:telegram, 400, _why}} -> post_plain(workspace, markdown, rows, opts)
      {:error, reason} -> {:error, reason}
    end
  end

  defp post_plain(workspace, text, rows, opts) do
    text
    |> Text.split(@longest_plain)
    |> post_parts(rows, fn part, rows ->
      message = %{text: part, reply_markup: Keyboard.markup(rows)}
      with {:ok, _posted} <- post(workspace, message, opts), do: :ok
    end)
  end

  defp post_parts([last], rows, post), do: post.(last, rows)

  defp post_parts([part | rest], rows, post) do
    with :ok <- post.(part, []), do: post_parts(rest, rows, post)
  end
end
