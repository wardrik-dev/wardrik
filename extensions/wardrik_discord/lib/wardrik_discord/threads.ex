defmodule WardrikDiscord.Threads do
  @moduledoc """
  Posts in a conversation's thread, and starts the thread when it doesn't exist yet.

    * A thread started from a message has the message's ID, so a conversation's thread is the
      message that started the conversation.
    * The thread is named after the start of that message.
    * A direct message has no threads. Its conversation's thread is the direct message channel
      itself, so posts there go in the channel.
  """

  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API
  alias WardrikDiscord.Text

  @unknown_channel 10_003
  @name 90
  @archive_minutes 10_080

  @doc """
  Returns the ID of the Discord channel that `thread` of `room` lives in: the room for a `nil`
  thread or a direct message, else the thread.
  """
  @spec locate(String.t(), String.t() | nil) :: String.t()
  def locate(room, nil), do: room
  def locate(room, room), do: room
  def locate(_room, thread), do: thread

  @doc """
  Posts `message` in `:thread` of `:room`, or in the room when `:thread` is `nil`. Starts the
  thread first if it doesn't exist yet.
  """
  @spec post(Workspace.t(), map(), room: String.t(), thread: String.t() | nil) ::
          {:ok, map()} | {:error, API.error()}
  def post(workspace, message, opts) do
    room = Keyword.fetch!(opts, :room)
    place = locate(room, opts[:thread])

    case API.post_message(workspace, place, message) do
      {:error, {:discord, @unknown_channel, _message}} when place != room ->
        start_and_post(workspace, message, room: room, thread: place)

      posted ->
        posted
    end
  end

  defp start_and_post(workspace, message, opts) do
    with :ok <- start(workspace, opts),
         do: API.post_message(workspace, opts[:thread], message)
  end

  defp start(workspace, opts) do
    room = opts[:room]
    thread = opts[:thread]
    name = name_thread(workspace, room, thread)
    started = %{name: name, auto_archive_duration: @archive_minutes}

    case API.request_in(workspace, :post, "/channels/#{room}/messages/#{thread}/threads",
           body: started
         ) do
      {:ok, _thread} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp name_thread(workspace, room, thread) do
    case API.request_in(workspace, :get, "/channels/#{room}/messages/#{thread}") do
      {:ok, %{"content" => content}} -> build_name(content)
      _unreadable -> "Conversation"
    end
  end

  defp build_name(content) do
    content
    |> String.replace(~r/<@!?\d+>/, "")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> Text.clip(@name)
    |> fill_name()
  end

  defp fill_name(""), do: "Conversation"
  defp fill_name(name), do: name
end
