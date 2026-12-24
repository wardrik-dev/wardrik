defmodule WardrikDiscord.Onboarding do
  @moduledoc """
  Says what the bot does: when it joins a server, and when someone uses `/help`.

  When the bot joins a server, it posts the welcome in the server's system channel, where Discord
  posts that members joined. A server without one gets it in its first text channel. A server the
  bot joined more than ten minutes before it connected gets nothing, so the bot greets each
  server once, and not again each time it connects.
  """

  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API

  @recent 600
  @text 0

  @welcome """
  👋 Hi! I bring this server's agents to Discord. Here's what you can do:

  - **Mention me** in a channel, and an agent answers in a thread. Replies in the thread need no \
  mention. The first mention in a channel picks the agent that answers there.
  - **Send me a direct message** to talk one to one.
  - **Approve or deny** what an agent asks to do: it asks in its thread, with buttons.
  - **Connect your accounts** where an agent needs them: it asks with a sign-in button, or use \
  `/connections connect`.
  - **Type `/`** to see the commands, such as `/agents list`, `/interrupts list` and \
  `/connections list`. Each does only what you may do, and only you see its answer.

  `/help` shows this again.
  """

  @doc "Returns what the bot says it does."
  @spec describe() :: String.t()
  def describe, do: String.trim(@welcome)

  @doc """
  Welcomes a server the bot just joined, from its `GUILD_CREATE` event. Does nothing for a server
  it joined before.
  """
  @spec welcome(Workspace.t(), map(), DateTime.t()) :: :ok | {:error, term()}
  def welcome(workspace, guild, now \\ DateTime.utc_now()) do
    with true <- joined_now?(guild, now),
         room when is_binary(room) <- find_room(guild),
         {:ok, _posted} <- API.post_message(workspace, room, %{content: describe()}) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      _skipped -> :ok
    end
  end

  defp joined_now?(%{"joined_at" => joined}, now) when is_binary(joined) do
    {:ok, joined, _offset} = DateTime.from_iso8601(joined)
    DateTime.diff(now, joined) <= @recent
  end

  defp joined_now?(_guild, _now), do: false

  defp find_room(%{"system_channel_id" => room}) when is_binary(room), do: room

  defp find_room(guild) do
    guild
    |> Map.get("channels", [])
    |> Enum.filter(&(&1["type"] == @text))
    |> Enum.sort_by(&Map.get(&1, "position", 0))
    |> Enum.find_value(& &1["id"])
  end
end
