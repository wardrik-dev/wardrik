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
  in. Use the ID when two servers have a channel of the same name. Mentions may follow it,
  separated by spaces, to ping people with the notice's first message:

    * `@here` pings everyone online in the channel, and `@everyone` everyone in it.
    * `@123456789012345678`, a user's ID, pings that user.
    * `@Oncall` pings the role of that name in the channel's server.

  For example, `#ops @Oncall @123456789012345678`. Nothing else in a notice pings anyone.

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
    [named | mentions] =
      opts
      |> Keyword.fetch!(:room)
      |> String.split()

    with {:ok, room} <- find_room(workspace, named),
         {:ok, mention} <- find_mentions(workspace, room, mentions),
         {:ok, first} <- post_messages(workspace, room, compose(workspace, notice, mention)) do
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

  defp find_mentions(_workspace, _room, []), do: {:ok, nil}

  defp find_mentions(workspace, room, mentions) do
    Enum.reduce_while(mentions, {:ok, {[], %{parse: [], users: [], roles: []}}}, fn mention,
                                                                                    {:ok, found} ->
      case find_mention(workspace, room, mention) do
        {:ok, kind, {text, id}} -> {:cont, {:ok, add_mention(found, kind, {text, id})}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
  end

  defp add_mention({texts, allowed}, :everyone, {text, _id}),
    do: {[text | texts], %{allowed | parse: ["everyone"]}}

  defp add_mention({texts, allowed}, kind, {text, id}),
    do: {[text | texts], Map.update!(allowed, kind, &[id | &1])}

  defp find_mention(_workspace, _room, mention) when mention in ["@here", "@everyone"],
    do: {:ok, :everyone, {mention, nil}}

  defp find_mention(workspace, room, "@" <> name) do
    if Regex.match?(~r/\A\d+\z/, name),
      do: {:ok, :users, {"<@#{name}>", name}},
      else: find_role(workspace, room, name)
  end

  defp find_mention(_workspace, _room, mention),
    do:
      {:error,
       "#{mention} isn't a mention: give @here, @everyone, a user's ID or a role's name after @"}

  defp find_role(workspace, room, name) do
    with {:ok, %{"guild_id" => guild}} <- API.request_in(workspace, :get, "/channels/#{room}"),
         {:ok, roles} <- API.request_in(workspace, :get, "/guilds/#{guild}/roles") do
      case Enum.find(roles, &(String.downcase(&1["name"]) == String.downcase(name))) do
        %{"id" => id} -> {:ok, :roles, {"<@&#{id}>", id}}
        nil -> {:error, "the channel's server has no role @#{name}"}
      end
    else
      {:ok, _direct} -> {:error, "@#{name} names a role, but the channel isn't in a server"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp compose(workspace, notice, mention) do
    workspace
    |> messages(notice)
    |> mention_first(mention)
  end

  defp mention_first(messages, nil), do: messages

  defp mention_first([first | rest], {texts, allowed}) do
    pings =
      texts
      |> Enum.reverse()
      |> Enum.join(" ")

    content = Text.clip(pings <> "\n" <> first.content, 2_000)
    [Map.merge(first, %{content: content, allowed_mentions: allowed}) | rest]
  end
end
