defmodule WardrikDiscord.Notices do
  @moduledoc """
  Posts a `Wardrik.Notice` in a Discord channel.

  | Notice      | Messages                                            |
  | ----------- | --------------------------------------------------- |
  | `:parked`   | one for each waiting call, with Approve and Deny    |
  | `:failed`   | why it failed                                       |
  | `:finished` | the answer, under the agent's name                  |

  Each names the agent by its name, with its ID in small text, or by its ID when it has no name.

  The room is a channel's ID, or `#name` for the channel of that name in the servers the bot is
  in. Use the ID when two servers have a channel of the same name.

  Replies in the thread of the first message go to the notice's agent, as do replies made with
  Discord's Reply on it. See `Wardrik.Chat.Rooms.start/2`.
  """

  alias Wardrik.Chat.Waiting
  alias Wardrik.Chat.Workspace
  alias Wardrik.Notice
  alias WardrikDiscord.API
  alias WardrikDiscord.Text

  @doc "Posts `notice` in `room`."
  @spec post(Workspace.t(), Notice.t(), room: String.t()) :: :ok | {:error, term()}
  def post(workspace, notice, opts) do
    with {:ok, room} <- find_room(workspace, Keyword.fetch!(opts, :room)),
         {:ok, first} <- post_messages(workspace, room, messages(workspace, notice)) do
      Wardrik.Chat.Rooms.start(workspace, room: room, thread: first, notice: notice)
    end
  end

  defp post_messages(workspace, room, [first | rest]) do
    with {:ok, %{"id" => id}} <- API.post_message(workspace, room, first),
         :ok <- post_rest(workspace, room, rest),
         do: {:ok, id}
  end

  defp post_rest(workspace, room, messages) do
    Enum.reduce_while(messages, :ok, fn message, :ok ->
      case API.post_message(workspace, room, message) do
        {:ok, _posted} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc "Returns the messages that post `notice`."
  @spec messages(Workspace.t(), Notice.t()) :: [map()]
  def messages(workspace, %Notice{kind: :parked} = notice) do
    calls = Waiting.from_notice(notice)

    heading =
      "#{label_agent(notice)} is waiting for someone to #{WardrikDiscord.Waiting.describe_asks(calls)}."

    WardrikDiscord.Waiting.messages(workspace, calls, heading: heading <> append_id(notice))
  end

  def messages(_workspace, %Notice{kind: :failed} = notice) do
    content =
      "⚠️ #{label_agent(notice)} stopped with an error: #{Text.escape(notice.reason)}" <>
        append_id(notice)

    [%{content: Text.clip(content, 2_000)}]
  end

  def messages(_workspace, %Notice{kind: :finished, text: text} = notice) do
    heading = "-# From #{label_agent(notice)}" <> id_suffix(notice)

    (heading <> "\n" <> (text || ""))
    |> Text.split()
    |> Enum.map(&%{content: &1})
  end

  defp label_agent(%Notice{name: nil, agent: agent}), do: Text.code(agent)
  defp label_agent(%Notice{name: name}), do: "**#{Text.escape(name)}**"

  defp append_id(%Notice{name: nil}), do: ""
  defp append_id(%Notice{agent: agent}), do: "\n-# " <> Text.code(agent)

  defp id_suffix(%Notice{name: nil}), do: ""
  defp id_suffix(%Notice{agent: agent}), do: " · " <> Text.code(agent)

  defp find_room(workspace, "#" <> name) do
    with {:ok, guilds} <- API.request_in(workspace, :get, "/users/@me/guilds") do
      guilds
      |> Enum.flat_map(&list_text_channels(workspace, &1))
      |> Enum.filter(&(&1["name"] == name))
      |> pick_room(name)
    end
  end

  defp find_room(_workspace, room), do: {:ok, room}

  defp list_text_channels(workspace, %{"id" => guild}) do
    case API.request_in(workspace, :get, "/guilds/#{guild}/channels") do
      {:ok, channels} -> Enum.filter(channels, &(&1["type"] in [0, 5]))
      {:error, _reason} -> []
    end
  end

  defp pick_room([%{"id" => room}], _name), do: {:ok, room}
  defp pick_room([], name), do: {:error, "the bot is in no server with a channel ##{name}"}

  defp pick_room(_several, name),
    do:
      {:error,
       "the bot is in more than one server with a channel ##{name}. Give the channel's ID."}
end
