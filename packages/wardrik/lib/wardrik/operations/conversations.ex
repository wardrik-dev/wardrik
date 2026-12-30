defmodule Wardrik.Operations.Conversations do
  @moduledoc """
  Keeps a record of each conversation except an agent's main conversation. The record holds the
  conversation's title, the sender of its first message, and the times its first and latest
  messages arrived. `Wardrik.Operations.Conversations.Recorder` writes the records as messages
  arrive. `list/2` serves the `conversations.list` operation.

  A conversation is a separate thread of messages with one agent: see [Talk to
  agents](talking.md).

    * The title is the start of the first message's text in the timeline.
    * A record stays after event retention drops the events it was made from.
    * Forgetting an agent deletes the records of its conversations. Clearing a conversation keeps
      its record.
    * The record says who reads the conversation. `Wardrik.Operations.Privacy` keeps a private
      conversation to its participants.
  """

  @behaviour Wardrik.Format

  alias Wardrik.Error
  alias Wardrik.EventLog.Encoder.Value
  alias Wardrik.EventLog.Timeline
  alias Wardrik.Operations.Conversations.Access
  alias Wardrik.Operations.Conversations.Messages
  alias Wardrik.Operations.Conversations.Record
  alias Wardrik.Operations.Privacy
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Operations.Visible
  alias Wardrik.Scope

  @title_length 60
  @default_limit 50

  @impl Wardrik.Format
  def version, do: 2

  @impl Wardrik.Format
  def dump(%Record{} = record) do
    %{
      "agent" => record.agent,
      "id" => record.id,
      "title" => record.title,
      "started_at" => DateTime.to_iso8601(record.started_at),
      "last_message_at" => DateTime.to_iso8601(record.last_message_at)
    }
    |> Value.put("sender", record.sender)
    |> Value.put("via", record.via)
    |> Value.put("trigger", record.trigger)
    |> put_participants(record.access)
  end

  @impl Wardrik.Format
  def load(1, json) do
    access = Access.choose(json)

    json
    |> put_participants(access)
    |> then(&load(2, &1))
  end

  def load(2, json) do
    {:ok, started_at, _offset} = DateTime.from_iso8601(json["started_at"])
    {:ok, last_message_at, _offset} = DateTime.from_iso8601(json["last_message_at"])

    {:ok,
     %Record{
       agent: json["agent"],
       id: json["id"],
       title: json["title"],
       started_at: started_at,
       last_message_at: last_message_at,
       sender: json["sender"],
       via: json["via"],
       trigger: json["trigger"],
       access: read_access(json)
     }}
  end

  defp put_participants(json, :shared), do: json
  defp put_participants(json, {:private, ids}), do: Map.put(json, "participants", ids)

  defp read_access(%{"participants" => ids}), do: {:private, ids}
  defp read_access(_json), do: :shared

  @doc """
  Lists the conversations of the agents that `scope` may see. The conversation with the latest
  message comes first.

  `input` takes these optional keys:

    * `"agent"` - lists only this agent's conversations.
    * `"sender"` - lists only the conversations whose first message this person sent, by ID.
    * `"query"` - lists only the conversations whose title contains this text, in any case.
    * `"limit"` - the most conversations to return. Defaults to #{@default_limit}.
    * `"after"` - the `"next"` cursor of the previous page.
  """
  @spec list(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def list(%Scope{wardrik: wardrik} = scope, input) do
    limit = Map.get(input, "limit", @default_limit)

    with {:ok, start} <- read_cursor(input["after"]) do
      filters = build_filters(scope, input)

      records = list_wanted(wardrik, input)
      visible = Visible.filter_agents(scope, %{}, Enum.map(records, & &1.agent))

      listed =
        records
        |> Enum.filter(&wanted?(visible, filters, &1))
        |> Enum.sort_by(&rank/1, :desc)
        |> Enum.drop_while(&after?(&1, start))
        |> Enum.take(limit + 1)

      {page, next} = paginate(listed, limit)
      {:ok, %{"conversations" => describe_page(scope, page), "next" => next}}
    end
  end

  @doc "Returns the records of the conversations of every agent."
  @spec list_saved(Wardrik.t()) :: [Record.t()]
  def list_saved(wardrik), do: read_records(wardrik, "")

  @doc "Returns the records of the agent `agent`'s conversations."
  @spec list_saved(Wardrik.t(), String.t()) :: [Record.t()]
  def list_saved(wardrik, agent) do
    prefix = encode_prefix(agent)
    read_records(wardrik, prefix)
  end

  @doc "Returns the record of the conversation `key`, or `nil` when it has none."
  @spec fetch_saved(Wardrik.t(), Wardrik.EventLog.log()) :: Record.t() | nil
  def fetch_saved(wardrik, {agent, id}) do
    key = encode_key(agent, id)

    wardrik
    |> store()
    |> Wardrik.Store.get(key)
  end

  @doc """
  Writes the record of the conversation `key` from its first message, `data`, in the encoding of the
  `message.created` event, unless the conversation has a record. `agent.ask` writes it
  before the message reaches the agent, so a private conversation is never without its record.
  """
  @spec start(Wardrik.t(), Wardrik.EventLog.log(), map()) :: :ok
  def start(wardrik, {agent, id}, data) do
    store = store(wardrik)
    key = encode_key(agent, id)

    if Wardrik.Store.get(store, key) == nil do
      record = start_record(agent, id, DateTime.utc_now(), data)
      {:ok, _vsn} = Wardrik.Store.put(store, key, record)
    end

    :ok
  end

  @doc """
  Records the message of `event`, a `wardrik.message.created` event in a conversation. The first
  message creates the conversation's record. Each later message updates the record's
  `last_message_at`.
  """
  @spec note_message(Wardrik.t(), Wardrik.Event.t()) :: :ok
  def note_message(wardrik, %Wardrik.Event{agent: agent, conversation: id} = event) do
    store = store(wardrik)
    key = encode_key(agent, id)

    record =
      case Wardrik.Store.get(store, key) do
        nil -> start_record(agent, id, event.time, event.data)
        record -> %{record | last_message_at: event.time}
      end

    {:ok, _vsn} = Wardrik.Store.put(store, key, record)
    :ok
  end

  @doc """
  Creates a record for each saved conversation that has no record. The record is built from the
  messages that are still in the conversation's log. If the log holds no message, the record's
  title is the conversation's ID, and its times are the current time.
  """
  @spec catch_up(Wardrik.t()) :: :ok
  def catch_up(wardrik) do
    store = store(wardrik)
    events = Wardrik.events(wardrik)

    saved =
      wardrik
      |> Wardrik.agents()
      |> WardrikCore.list()

    recorded =
      store
      |> Wardrik.Store.keys("")
      |> MapSet.new()

    for {agent, id} <- saved,
        id != nil,
        key = encode_key(agent, id),
        not MapSet.member?(recorded, key),
        Wardrik.Store.get(store, key) == nil do
      {messages, _cursor} = Wardrik.EventLog.view(events, {agent, id}, Messages)
      {:ok, _vsn} = Wardrik.Store.put(store, key, build_record(agent, id, messages))
    end

    :ok
  end

  @doc """
  Puts the title of the conversation `key` into `output` under `"title"`, when `scope` reads the
  conversation. Leaves `output` as it is for an agent's main conversation, and for a conversation
  that has no record yet.
  """
  @spec put_title(map(), Scope.t(), Wardrik.EventLog.log()) :: map()
  def put_title(output, _scope, {_agent, nil}), do: output

  def put_title(output, %Scope{wardrik: wardrik} = scope, key) do
    record = fetch_saved(wardrik, key)
    put_readable(output, scope, record)
  end

  defp put_readable(output, _scope, nil), do: output

  defp put_readable(output, scope, %Record{title: title, access: access}) do
    case Access.reads?(scope, access) do
      true -> Map.put(output, "title", title)
      false -> output
    end
  end

  @doc "Deletes the record of the conversation `key`."
  @spec delete(Wardrik.t(), Wardrik.EventLog.log()) :: :ok | {:error, term()}
  def delete(wardrik, {agent, id}) do
    key = encode_key(agent, id)

    wardrik
    |> store()
    |> Wardrik.Store.delete(key)
  end

  @doc "Deletes the records of the agent `agent`'s conversations."
  @spec delete_agent(Wardrik.t(), String.t()) :: :ok
  def delete_agent(wardrik, agent) do
    store = store(wardrik)
    prefix = encode_prefix(agent)

    for key <- Wardrik.Store.keys(store, prefix), do: :ok = Wardrik.Store.delete(store, key)

    :ok
  end

  @doc """
  Returns the fields that `agents.list` adds for an agent, from the records of the agent's
  conversations. `"conversations"` is the number of records. `"last_message_at"` is the time the
  latest message arrived in any of them, or `nil` when there are no records.
  """
  @spec summarize_agent([Record.t()]) :: map()
  def summarize_agent(records) do
    latest =
      records
      |> Enum.map(& &1.last_message_at)
      |> Enum.max(DateTime, fn -> nil end)

    %{"conversations" => length(records), "last_message_at" => format_time(latest)}
  end

  defp list_wanted(wardrik, %{"agent" => agent}), do: list_saved(wardrik, agent)
  defp list_wanted(wardrik, _input), do: list_saved(wardrik)

  defp read_records(wardrik, prefix) do
    wardrik
    |> store()
    |> Wardrik.Store.entries(prefix)
    |> Enum.map(fn {_key, record, _vsn} -> record end)
  end

  defp build_record(agent, id, %{first: nil}) do
    now = DateTime.utc_now()

    %Record{
      agent: agent,
      id: id,
      title: id,
      started_at: now,
      last_message_at: now,
      sender: nil,
      via: nil,
      trigger: nil,
      access: :shared
    }
  end

  defp build_record(agent, id, %{first: {time, data}, last: last}),
    do: %{start_record(agent, id, time, data) | last_message_at: last}

  defp start_record(agent, id, time, data) do
    %Record{
      agent: agent,
      id: id,
      title: write_title(data),
      started_at: time,
      last_message_at: time,
      sender: data["sender"],
      via: data["via"],
      trigger: data["trigger"],
      access: Access.choose(data)
    }
  end

  defp write_title(data) do
    text =
      data
      |> Timeline.describe_message()
      |> String.split()
      |> Enum.join(" ")

    shorten(text, String.length(text))
  end

  defp shorten("", _length), do: "Untitled"
  defp shorten(text, length) when length <= @title_length, do: text
  defp shorten(text, _length), do: String.slice(text, 0, @title_length - 1) <> "…"

  defp describe_page(%Scope{wardrik: wardrik} = scope, page) do
    keys = Enum.map(page, &{&1.agent, &1.id})

    activities =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.activities(keys)

    standings = Snapshot.list_standings(wardrik, activities)

    for record <- page,
        key = {record.agent, record.id},
        do: describe(scope, record, {activities[key], standings[key]})
  end

  defp describe(scope, record, {activity, %{"status" => status}}) do
    waiting = Snapshot.interrupts(activity)

    %{
      "agent" => record.agent,
      "id" => record.id,
      "title" => record.title,
      "started_at" => DateTime.to_iso8601(record.started_at),
      "last_message_at" => DateTime.to_iso8601(record.last_message_at),
      "status" => status,
      "waiting" => length(waiting)
    }
    |> Value.put("sender", record.sender)
    |> Value.put("via", record.via)
    |> Value.put("trigger", record.trigger)
    |> Privacy.describe(scope, record.access)
  end

  defp wanted?(visible, filters, record),
    do: record.agent in visible and Enum.all?(filters, & &1.(record))

  defp build_filters(scope, input) do
    input
    |> Map.take(["sender", "query"])
    |> Enum.map(&build_filter(scope, &1))
  end

  defp build_filter(_scope, {"sender", id}), do: &match?(%{sender: %{"id" => ^id}}, &1)

  defp build_filter(scope, {"query", query}) do
    wanted = String.downcase(query)

    fn record ->
      title = String.downcase(record.title)
      Access.reads?(scope, record.access) and String.contains?(title, wanted)
    end
  end

  defp rank(record),
    do: {DateTime.to_unix(record.last_message_at, :microsecond), record.agent, record.id}

  defp after?(_record, :start), do: false
  defp after?(record, start), do: rank(record) >= start

  defp paginate(listed, limit) when length(listed) > limit do
    page = Enum.take(listed, limit)
    last = List.last(page)
    {page, write_cursor(last)}
  end

  defp paginate(listed, _limit), do: {listed, nil}

  defp write_cursor(record) do
    {at, agent, id} = rank(record)

    [at, agent, id]
    |> JSON.encode!()
    |> Base.url_encode64(padding: false)
  end

  defp read_cursor(nil), do: {:ok, :start}

  defp read_cursor(cursor) do
    with {:ok, json} <- Base.url_decode64(cursor, padding: false),
         {:ok, [at, agent, id]} when is_integer(at) <- JSON.decode(json) do
      {:ok, {at, agent, id}}
    else
      _unreadable -> {:error, Error.new(:invalid_request, "The cursor doesn't read.")}
    end
  end

  defp format_time(nil), do: nil
  defp format_time(time), do: DateTime.to_iso8601(time)

  defp store(%Wardrik{store: store}),
    do: Wardrik.Store.scope(store, "wardrik_conversations", format: __MODULE__)

  defp encode_key(agent, id), do: encode_prefix(agent) <> URI.encode_www_form(id)

  defp encode_prefix(agent), do: URI.encode_www_form(agent) <> "/"
end
