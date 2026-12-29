defmodule WardrikTelegram.Notices do
  @moduledoc """
  Posts a `Wardrik.Notice` in a Telegram chat.

  | Notice      | Messages                                            |
  | ----------- | --------------------------------------------------- |
  | `:parked`   | one for each waiting call, with Approve and Deny    |
  | `:failed`   | why it failed                                       |
  | `:finished` | the answer, under the agent's name                  |

  The room is one of these:

    * A person's user ID, such as `123456789`, for their private chat with the bot. They must have
      started the chat, because Telegram doesn't let a bot write to someone first.
    * A group's or channel's ID, such as `-1001234567890`.
    * The username of a public group or channel, such as `@acme_updates`.

  Replies to the notice go to the notice's agent. See `Wardrik.Chat.Rooms.start/2`.
  """

  alias Wardrik.Chat.Rooms
  alias Wardrik.Chat.Waiting
  alias Wardrik.Chat.Workspace
  alias Wardrik.Notice
  alias WardrikTelegram.API
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads

  @longest_rich 30_000
  @longest_plain 3_000

  @doc """
  Posts `notice` in `:room`. Posts it as plain text when Telegram refuses its formatting.
  """
  @spec post(Workspace.t(), Notice.t(), room: String.t()) :: :ok | {:error, term()}
  def post(workspace, notice, opts) do
    room = Keyword.fetch!(opts, :room)

    with {:error, {:telegram, 400, _why}} <- post_formatted(workspace, notice, room),
         do: post_plain(workspace, notice, room)
  end

  defp post_formatted(workspace, %Notice{kind: :finished, text: text} = notice, room) do
    heading = "From **#{Text.escape_markdown(notice.name || notice.agent)}**"

    [first | rest] =
      Text.split(heading <> "\n\n" <> Text.keep_text(text || ""), @longest_rich)

    message = %{rich_message: %{markdown: first}}

    with {:ok, place} <- open(workspace, notice, {"sendRichMessage", message}, room),
         do: post_each(rest, &Threads.post_markdown(workspace, &1, [rows: []] ++ place))
  end

  defp post_formatted(workspace, %Notice{kind: :parked} = notice, room) do
    calls = Waiting.from_notice(notice)

    heading =
      "#{label_agent(notice)} is waiting for someone to #{WardrikTelegram.Waiting.describe_asks(calls)}."

    [first | rest] = WardrikTelegram.Waiting.messages(workspace, calls, heading: heading)

    with {:ok, place} <- open(workspace, notice, {"sendMessage", first}, room),
         do: post_each(rest, &post_next(workspace, &1, place))
  end

  defp post_formatted(workspace, %Notice{kind: :failed} = notice, room) do
    reason =
      notice.reason
      |> Text.clip(@longest_plain)
      |> Text.escape()

    message =
      Keyboard.message("⚠️ #{label_agent(notice)} stopped with an error: #{reason}", [])

    with {:ok, _place} <- open(workspace, notice, {"sendMessage", message}, room), do: :ok
  end

  defp post_plain(workspace, notice, room) do
    [first | rest] =
      "#{notice.name || notice.agent}: #{Notice.describe(notice)}"
      |> Text.split(@longest_plain)
      |> Enum.map(&%{text: &1})

    with {:ok, place} <- open(workspace, notice, {"sendMessage", first}, room),
         do: post_each(rest, &post_next(workspace, &1, place))
  end

  defp open(workspace, notice, {method, message}, room) do
    placed = Map.put(message, :chat_id, room)

    with {:ok, %{"message_id" => id, "chat" => %{"id" => chat}}} <-
           API.request_in(workspace, method, placed) do
      place = [room: to_string(chat), thread: to_string(id)]
      :ok = Rooms.start(workspace, [notice: notice] ++ place)
      {:ok, place}
    end
  end

  defp post_next(workspace, message, place) do
    with {:ok, _posted} <- Threads.post(workspace, message, place), do: :ok
  end

  defp post_each(messages, post) do
    Enum.reduce_while(messages, :ok, fn message, :ok ->
      case post.(message) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp label_agent(%Notice{name: nil, agent: agent}), do: Text.code(agent)
  defp label_agent(%Notice{name: name}), do: "<b>#{Text.escape(name)}</b>"
end
