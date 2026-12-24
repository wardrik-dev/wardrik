defmodule WardrikDiscord.Events do
  @moduledoc """
  Routes the events Discord sends the bot, whether they come over its gateway or from a relay.

    * Keeps the parent channel of each thread it hears of, so a message in a thread reaches the
      thread's conversation.
    * Returns the work each event needs, for the caller to run in a task of its own.

  `WardrikDiscord.Gateway` and `WardrikDiscord.Relay` each keep one, with the bot's user ID once
  they know it.
  """

  alias Wardrik.Chat.Channel
  alias WardrikDiscord.Dispatch

  @enforce_keys [:channel]
  defstruct [:channel, :bot, parents: %{}]

  @type t() :: %__MODULE__{
          channel: Channel.t(),
          bot: String.t() | nil,
          parents: %{String.t() => String.t() | nil}
        }

  @threads [10, 11, 12]

  @doc "Returns the events of `channel`, before the bot's user ID is known."
  @spec new(Channel.t()) :: t()
  def new(channel), do: %__MODULE__{channel: channel}

  @doc """
  Takes the event `type` with `data`. Returns the events with what the event taught them, and the
  work to run for it, or `nil`.
  """
  @spec handle(t(), String.t(), map()) :: {t(), (-> term()) | nil}
  def handle(events, "GUILD_CREATE", data) do
    places = Map.get(data, "channels", []) ++ Map.get(data, "threads", [])
    events = put_parents(events, places)
    {events, fn -> Dispatch.guild(events.channel, data) end}
  end

  def handle(events, "THREAD_LIST_SYNC", data),
    do: {put_parents(events, Map.get(data, "threads", [])), nil}

  def handle(events, type, data)
      when type in ["THREAD_CREATE", "THREAD_UPDATE", "CHANNEL_CREATE"],
      do: {put_parents(events, [data]), nil}

  def handle(events, "MESSAGE_CREATE", data) do
    parent = Map.fetch(events.parents, data["channel_id"])
    opts = [bot: events.bot, parent: parent]
    {events, fn -> Dispatch.message(events.channel, data, opts) end}
  end

  def handle(events, "INTERACTION_CREATE", data),
    do: {events, fn -> Dispatch.interaction(events.channel, data, bot: events.bot) end}

  def handle(events, _type, _data), do: {events, nil}

  defp put_parents(events, places) do
    parents = Map.new(places, &read_parent/1)
    %{events | parents: Map.merge(events.parents, parents)}
  end

  defp read_parent(%{"id" => id, "type" => type, "parent_id" => parent}) when type in @threads,
    do: {id, parent}

  defp read_parent(%{"id" => id}), do: {id, nil}
end
