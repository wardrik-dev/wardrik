defmodule Wardrik.EventLog do
  @moduledoc """
  Keeps a history of everything that each agent did: each message, run, tool call, decision and
  failure.

  Each entry is an event, such as `wardrik.run.completed`. The log works like the activity feed of a
  web app: you can read back what happened, or follow it as new events arrive.

  Wardrik keeps this log for every agent, and deletes events after 30 days. The `:retention` option
  changes that. In your app, read it with
  `Wardrik.Agent.events/2` and `Wardrik.Agent.stream_events/3`, which check that the user may see the
  agent:

      {:ok, page} = Wardrik.Agent.events(scope, "support")

  This module reads the log without that check. To write events to your own database as they happen, use
  a `Wardrik.Listener`. [Events](events.md) shows each way.

  ## Logs

  Each conversation has its own log, `{agent, conversation}`. The main one is `{agent, nil}`.
  Functions that read take a list of:

    * `"agt_1"` - the agent and all its conversations.
    * `{"agt_1", "C1"}` - one conversation.

  `subscribe/2` also takes `:all`, for every agent's events as they happen. To ship every event
  out, to your warehouse or tracing, give the events a `Wardrik.Sink`.

  If the store fails to keep an event, the event log tries again up to three times, after waits
  that double from about a second up to four seconds. The `:retries` option sets these numbers.
  If the last try fails too, the event log logs an error and still sends the event to the
  processes that follow the log, without a sequence number. A stream
  that waits for the end of a run therefore still ends. A later read of the log doesn't have the
  event.

  Every function raises `ArgumentError` if `name` isn't started.

  ## With WardrikCore alone

  `Wardrik` does this for you. Do it yourself only to use this part with `WardrikCore` and without
  `Wardrik`:

      children = [
        {Wardrik.Store, store},
        {Wardrik.EventLog, name: MyApp.Events, store: store, deployment: "acme-prod"}
      ]

      WardrikCore.start_agent(
        agent_id: "agt_1",
        model: "anthropic:claude-haiku-4-5",
        events: {Wardrik.EventLog, MyApp.Events}
      )

      {:ok, stream} = Wardrik.EventLog.stream(MyApp.Events, ["agt_1"])
      Enum.each(stream, fn {event, cursor} -> save(event, Wardrik.EventLog.Cursor.encode(cursor)) end)
  """

  @behaviour WardrikCore.Events

  use Supervisor

  alias Wardrik.EventLog.Activity
  alias Wardrik.EventLog.Audit
  alias Wardrik.EventLog.Checkpoint
  alias Wardrik.EventLog.CloudEvent
  alias Wardrik.EventLog.Cursor
  alias Wardrik.EventLog.Encoder
  alias Wardrik.EventLog.Heads
  alias Wardrik.EventLog.Log
  alias Wardrik.EventLog.Reader
  alias Wardrik.EventLog.Retention
  alias Wardrik.EventLog.Subscribers
  alias Wardrik.EventLog.Tail
  alias Wardrik.EventLog.View
  alias WardrikCore.Retry

  require Logger

  @typedoc "One conversation's log. `conversation` is `nil` for the agent's main one."
  @type log() :: {agent :: String.t(), conversation :: String.t() | nil}

  @typedoc "An agent ID, for its main conversation, or a `t:log/0`."
  @type agent() :: String.t() | log()

  @typedoc "The logs to read: agent IDs, each with all its conversations, and single logs."
  @type resources() :: [String.t() | log()]

  @default_limit 100
  @max_limit 500
  @heads_timeout :timer.seconds(5)

  @start_options NimbleOptions.new!(
                   name: [type: :atom, required: true, doc: "The registered event log name."],
                   store: [
                     type: :any,
                     required: true,
                     doc: "The Wardrik.Store used for event logs."
                   ],
                   deployment: [
                     type: :string,
                     default: "local",
                     doc: "The deployment name in each event's source."
                   ],
                   retention: [
                     type: {:or, [:non_neg_integer, {:in, [:infinity]}]},
                     default: 30,
                     doc: "Days to retain events, or :infinity."
                   ],
                   sinks: [
                     type: {:list, :any},
                     default: [],
                     doc: "Wardrik.Sink modules or {module, opts} entries called after storage."
                   ],
                   retries: [
                     type: :keyword_list,
                     default: [attempts: 3, max_wait: 4_000],
                     doc:
                       "How often to try again to keep an event that the store failed to keep, with the options of `WardrikCore.Retry`."
                   ]
                 )

  @doc """
  Starts the events.

      Wardrik.EventLog.start_link(name: MyApp.Events, store: store, deployment: "acme-prod")

  ## Options

  #{NimbleOptions.docs(@start_options)}
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    allowed =
      Enum.map(@start_options.schema, fn {key, settings} ->
        case Keyword.fetch(settings, :default) do
          {:ok, default} -> {key, default}
          :error -> key
        end
      end)

    opts = Keyword.validate!(opts, allowed)
    Supervisor.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  @impl WardrikCore.Events
  def handle_event(event, events) do
    settings = settings(events)

    log = {event.metadata.agent_id, event.metadata[:conversation]}

    for cloud_event <- Encoder.encode(event, settings.deployment) do
      published = publish(settings, log, cloud_event)
      change(settings, log, published, event.time, event.metadata[:span])
      sunk(settings, published)
    end

    :ok
  end

  @doc """
  Returns whether `resource` covers `log`.

      Wardrik.EventLog.covers?("agt_1", {"agt_1", "C1"})
      #=> true
  """
  @spec covers?(:all | String.t() | log(), log()) :: boolean()
  def covers?(:all, _log), do: true
  def covers?({_agent, _conversation} = log, log), do: true
  def covers?(agent, {agent, _conversation}) when is_binary(agent), do: true
  def covers?(_resource, _log), do: false

  @doc """
  Writes `{type, subject, data}` to an agent's log, beside the agent's own events.

      data = %{"trigger" => %{"name" => "daily"}, "status" => "asked"}
      :ok = Wardrik.EventLog.append(MyApp.Events, "agt_1", {"trigger.fired", "triggers/daily", data})

  `type` is a `WardrikProtocol` event type without its `wardrik.` prefix.

  ## Options

    * `:span` - the `WardrikCore.Span` the event happened in.
  """
  @spec append(atom(), agent(), {String.t(), String.t(), map()}, keyword()) :: :ok
  def append(events, agent, {type, subject, data}, opts \\ []) do
    log = log(agent)
    settings = settings(events)
    time = DateTime.utc_now()
    span = Keyword.get(opts, :span)

    cloud_event =
      CloudEvent.new(type,
        subject: subject,
        data: data,
        deployment: settings.deployment,
        log: log,
        time: time,
        span: span
      )

    published = publish(settings, log, cloud_event)
    change(settings, log, published, time, span)
    sunk(settings, published)
  end

  @doc """
  Subscribes the calling process to `resources`, or `:all`. It receives `{Wardrik.EventLog, log, event}`.

  In a cluster, `subscribe/2` returns once every node lists the subscription, so the calling
  process receives each event that any node writes after `subscribe/2` returns.
  """
  @spec subscribe(atom(), resources() | :all) :: :ok
  def subscribe(events, resources), do: Subscribers.subscribe(settings(events).group, resources)

  @doc "Unsubscribes the calling process from `resources`, or `:all`."
  @spec unsubscribe(atom(), resources() | :all) :: :ok
  def unsubscribe(events, resources),
    do: Subscribers.unsubscribe(settings(events).group, resources)

  @doc "Returns the cursor after the last event. Pass it as `:after` to read only newer events."
  @spec head(atom(), resources()) :: String.t()
  def head(events, resources) do
    events
    |> settings()
    |> Reader.head(resources)
    |> Cursor.encode()
  end

  @doc """
  Returns the cursor before the agent got the message `id`, or `:error` if no kept event has it.
  The events after the cursor include the run that answers it.

      {:ok, cursor} = Wardrik.EventLog.find_message(MyApp.Events, {"agt_1", "C1"}, "msg_01")
  """
  @spec find_message(atom(), log(), String.t()) :: {:ok, String.t()} | :error
  def find_message(events, log, id) do
    entry =
      events
      |> settings()
      |> Reader.all_back(log)
      |> Enum.find(&match?({_log, _sequence, %{"data" => %{"message" => %{"id" => ^id}}}}, &1))

    case entry do
      {^log, sequence, _event} -> {:ok, Cursor.encode(%{log => sequence - 1})}
      nil -> :error
    end
  end

  @doc """
  Returns a page of kept events, oldest first, or newest first with `order: :newest`.

      {:ok, %{events: events, next: next}} = Wardrik.EventLog.page(MyApp.Events, ["agt_1"], limit: 100)
      {:ok, %{events: more}} = Wardrik.EventLog.page(MyApp.Events, ["agt_1"], after: next)

      {:ok, %{events: latest, next: older}} =
        Wardrik.EventLog.page(MyApp.Events, ["agt_1"], order: :newest, limit: 20)

      {:ok, %{events: before}} =
        Wardrik.EventLog.page(MyApp.Events, ["agt_1"], order: :newest, before: older)

    * `next` is the cursor after the page, or before it with `order: :newest`.
    * Oldest first, it starts with a `wardrik.events.dropped` if retention dropped events after the
      cursor. Newest first, it stops at the oldest event kept.
    * Returns `{:error, :invalid_cursor}` for a bad cursor.

  ## Options

    * `:order` - `:oldest` (default) or `:newest` first.
    * `:after` - oldest first, the cursor to read after. The start unless set.
    * `:before` - newest first, the cursor to read before. The end unless set.
    * `:limit` - the most events to return. `100` unless set, and never more than `500`.
  """
  @spec page(atom(), resources(), keyword()) ::
          {:ok, %{events: [map()], next: String.t()}} | {:error, :invalid_cursor}
  def page(events, resources, opts \\ []) do
    limit =
      opts
      |> Keyword.get(:limit, @default_limit)
      |> min(@max_limit)

    case Keyword.get(opts, :order, :oldest) do
      :oldest -> forward(events, resources, opts[:after], limit)
      :newest -> backward(events, resources, opts[:before], limit)
    end
  end

  defp backward(events, resources, before, limit) do
    with {:ok, cursor} <- before_cursor(before) do
      settings = settings(events)
      {read, next} = Reader.page_back(settings, resources, before: cursor, limit: limit)

      {:ok,
       %{events: for({_log, _sequence, event} <- read, do: event), next: Cursor.encode(next)}}
    end
  end

  defp before_cursor(nil), do: {:ok, nil}
  defp before_cursor(text), do: after_cursor(text)

  defp forward(events, resources, after_text, limit) do
    with {:ok, cursor} <- after_cursor(after_text) do
      settings = settings(events)
      {read, next} = Reader.page(settings, resources, after: cursor, limit: limit)

      {:ok,
       %{events: for({_log, _sequence, event} <- read, do: event), next: Cursor.encode(next)}}
    end
  end

  @doc """
  Streams `{event, cursor}`: kept events after `:after`, then new ones as they're written.

      {:ok, stream} = Wardrik.EventLog.stream(MyApp.Events, [{"agt_1", "C1"}], after: saved)

      Enum.each(stream, fn {event, cursor} ->
        IO.puts(event["type"])
        save(Wardrik.EventLog.Cursor.encode(cursor))
      end)

    * New events include live ones, such as `wardrik.message.delta`.
    * No event is skipped or repeated.
    * Returns `{:error, :invalid_cursor}` for a bad `:after`.

  ## Options

    * `:after` - the cursor to read after. The next event written unless set.
    * `:types` - the event types to take, such as `["wardrik.run.completed"]`. Every type unless set.
      A `wardrik.events.dropped` always comes through.
  """
  @spec stream(atom(), resources(), keyword()) ::
          {:ok, Enumerable.t({map(), Cursor.t()})} | {:error, :invalid_cursor}
  def stream(events, resources, opts \\ []) do
    opts = Keyword.validate!(opts, [:after, types: :all])

    with {:ok, cursor} <- stream_cursor(opts[:after]) do
      settings = settings(events)
      {:ok, Tail.stream(settings, resources, after: cursor, types: opts[:types])}
    end
  end

  @doc """
  Returns what an agent is doing now. See `Wardrik.EventLog.Activity`.

      Wardrik.EventLog.activity(MyApp.Events, "agt_1")
      Wardrik.EventLog.activity(MyApp.Events, {"agt_1", "C1"})
      #=> %{"doing" => [...], "since" => "2026-10-22T09:00:03.000000Z", "pending" => 1}
  """
  @spec activity(atom(), agent()) :: map()
  def activity(events, agent) do
    events
    |> settings()
    |> load(log(agent))
  end

  @doc """
  Returns what each of `agents` is doing now, by log. The number of reads doesn't grow with the number
  of agents, except for the agents whose logs moved on since this node last read them.

      Wardrik.EventLog.activities(MyApp.Events, [{"agt_1", nil}, {"agt_1", "C1"}])
      #=> %{{"agt_1", nil} => %{"doing" => [], ...}, {"agt_1", "C1"} => %{"doing" => [], ...}}
  """
  @spec activities(atom(), [agent()]) :: %{log() => map()}
  def activities(events, agents) do
    settings = settings(events)
    logs = Enum.map(agents, &log/1)

    cached =
      for log <- logs,
          {:ok, folded} <- [Heads.fetch(settings.heads, {:activity, log})],
          into: %{},
          do: {log, folded}

    positions = for {log, {sequence, _activity}} <- cached, do: {log, sequence}
    newer = Log.list_newer(settings.store, positions)
    current = Map.drop(cached, newer)

    Map.new(logs, fn log -> {log, read_activity(settings, log, current)} end)
  end

  defp read_activity(_settings, log, current) when is_map_key(current, log) do
    {_sequence, activity} = Map.fetch!(current, log)
    activity
  end

  defp read_activity(settings, log, _current), do: load(settings, log)

  @doc """
  Folds a log's kept events into a `Wardrik.EventLog.View`. Returns its state and the cursor after.

      {timeline, cursor} = Wardrik.EventLog.view(MyApp.Events, "agt_1", Wardrik.EventLog.Timeline)

  `opts` go to `c:Wardrik.EventLog.View.init/1`.
  """
  @spec view(atom(), agent(), module(), keyword()) :: {term(), Cursor.t()}
  def view(events, agent, view, opts \\ []) do
    log = log(agent)

    events
    |> settings()
    |> Reader.all(log)
    |> Enum.reduce({view.init(opts), %{log => 0}}, &fold(view, &1, &2))
  end

  @doc """
  Folds a log's newest kept events into a `Wardrik.EventLog.View`. Returns its state and the cursor
  after.

  `take` gets a stream of the log's events, newest first, and returns the ones to fold, oldest first.
  Reading stops where `take` stops, so a view that needs only the newest events doesn't read the
  whole log.

      Wardrik.EventLog.view_back(MyApp.Events, "agt_1", Timeline, &Timeline.take_page(&1, limit: 30))
  """
  @spec view_back(atom(), agent(), module(), (Enumerable.t() -> [CloudEvent.t()])) ::
          {term(), Cursor.t()}
  def view_back(events, agent, view, take) do
    log = log(agent)

    taken =
      events
      |> settings()
      |> Reader.all_back(log)
      |> Stream.map(&elem(&1, 2))
      |> take.()

    {View.fold(taken, view), cursor_after(log, taken)}
  end

  defp cursor_after(log, []), do: %{log => 0}

  defp cursor_after(log, taken) do
    sequence =
      taken
      |> List.last()
      |> Map.fetch!("sequence")
      |> String.to_integer()

    %{log => sequence}
  end

  @doc """
  Writes `{type, subject, data}` to the audit, the log of who changed what.

      change = {"agent.forgotten", "agents/agt_1", %{"agent" => %{"id" => "agt_1"}}}
      :ok = Wardrik.EventLog.record(MyApp.Events, change, actor: %Wardrik.Principal{id: "user_42"})

  ## Options

    * `:actor` - the `Wardrik.Principal` who made the change.
    * `:assumed_by` - the principals who acted for them, first to last. `[]` unless set.
    * `:span` - the `WardrikCore.Span` the change happened in.
  """
  @spec record(atom(), {String.t(), String.t(), map()}, keyword()) :: :ok | {:error, term()}
  def record(events, change, opts \\ []) do
    opts = Keyword.validate!(opts, [:actor, :span, assumed_by: []])

    settings = settings(events)

    with {:ok, recorded} <- Audit.record(settings, change, opts),
         do: Wardrik.Sink.deliver(settings.sinks, recorded)
  end

  @doc """
  Returns a page of the audit, oldest first, or newest first with `order: :newest`.

      %{events: changes, next: next} = Wardrik.EventLog.audit(MyApp.Events, limit: 100)
      %{events: more} = Wardrik.EventLog.audit(MyApp.Events, after: next)

      %{events: latest, next: older} = Wardrik.EventLog.audit(MyApp.Events, order: :newest)
      %{events: before} = Wardrik.EventLog.audit(MyApp.Events, order: :newest, before: older)

  `next` is the sequence number to pass as `:after` for the next page, or as `:before` with
  `order: :newest`.

  ## Options

    * `:order` - `:oldest` (default) or `:newest` first.
    * `:after` - oldest first, the sequence number to read after. `0` unless set.
    * `:before` - newest first, the sequence number to read before. The end unless set.
    * `:limit` - the most changes to return. `100` unless set, and never more than `500`.
  """
  @spec audit(atom(), keyword()) :: %{events: [map()], next: non_neg_integer()}
  def audit(events, opts \\ []) do
    limit =
      opts
      |> Keyword.get(:limit, @default_limit)
      |> min(@max_limit)

    settings = settings(events)

    {changes, next} =
      case Keyword.get(opts, :order, :oldest) do
        :oldest -> Audit.page(settings, Keyword.get(opts, :after, 0), limit)
        :newest -> Audit.page_back(settings, opts[:before], limit)
      end

    %{events: changes, next: next}
  end

  @doc """
  Deletes the logs `resources` names, with every event in them, from the store.

      :ok = Wardrik.EventLog.delete(MyApp.Events, ["agt_1"])
      :ok = Wardrik.EventLog.delete(MyApp.Events, [{"agt_2", "C1"}])

    * An agent ID deletes the agent's main log and the log of each of its conversations.
    * Each node in the cluster forgets what it counted of the logs, so a log written again
      starts at sequence 1.
    * Subscribers aren't told. Stop the agent before deleting its logs, or its next event starts
      a new log.
    * The audit isn't changed. It keeps who changed what until retention drops it.
  """
  @spec delete(atom(), resources()) :: :ok | {:error, term()}
  def delete(events, resources) do
    settings = settings(events)

    logs =
      resources
      |> Enum.flat_map(&expand_log(settings.store, &1))
      |> Enum.uniq()

    deleted =
      Enum.flat_map(
        logs,
        &[Log.delete(settings.store, &1), Checkpoint.delete(settings.activity, &1)]
      )

    forget_heads(settings, logs)
    Enum.find(deleted, :ok, &match?({:error, _reason}, &1))
  end

  defp expand_log(store, agent) when is_binary(agent), do: Log.logs(store, agent)
  defp expand_log(_store, {_agent, _conversation} = log), do: [log]

  defp forget_heads(settings, logs) do
    keys = Enum.flat_map(logs, &[{:activity, &1} | Log.head_keys(settings.store, &1)])
    nodes = [node() | Node.list()]
    _results = :erpc.multicall(nodes, Heads, :drop, [settings.heads, keys], @heads_timeout)
    :ok
  end

  @doc "Drops events and audit changes written before `cutoff`. Runs hourly."
  @spec trim(atom(), DateTime.t()) :: :ok
  def trim(events, cutoff) do
    settings = settings(events)
    Retention.trim(settings.store, cutoff)
    Retention.trim(settings.audit, cutoff)
  end

  @impl Supervisor
  def init(opts) do
    name = Keyword.fetch!(opts, :name)
    store = Keyword.fetch!(opts, :store)

    settings = %{
      store: Wardrik.Store.scope(store, "wardrik_events"),
      audit: Wardrik.Store.scope(store, "wardrik_audit"),
      activity: Wardrik.Store.scope(store, "wardrik_activity", format: Checkpoint),
      deployment: Keyword.fetch!(opts, :deployment),
      retention: Keyword.fetch!(opts, :retention),
      sinks: Keyword.fetch!(opts, :sinks),
      retries: Keyword.fetch!(opts, :retries),
      heads: Module.concat(name, "Heads"),
      search: Log.choose_search(store),
      group: Module.concat(name, "Group")
    }

    # The group holds the subscriptions, and a new one has none. Without it the event log stops, so
    # its supervisor restarts the subscribers too.
    group =
      Supervisor.child_spec({Subscribers, settings.group},
        restart: :temporary,
        significant: true
      )

    children = [{Heads, settings}, group | retention(settings)]
    Supervisor.init(children, strategy: :one_for_one, auto_shutdown: :any_significant)
  end

  defp retention(%{retention: :infinity}), do: []
  defp retention(settings), do: [{Retention, settings}]

  defp publish(settings, log, cloud_event) do
    if WardrikProtocol.live?(cloud_event["type"]),
      do: Subscribers.publish(settings.group, log, cloud_event),
      else: keep(settings, log, cloud_event)
  end

  # Sinks come last, once what the event changed is in place for whoever they tell.
  defp sunk(settings, {:kept, event}), do: Wardrik.Sink.deliver(settings.sinks, event)
  defp sunk(_settings, _not_kept), do: :ok

  defp fold(view, {_log, _sequence, event} = entry, {state, cursor}),
    do: {view.handle_event(event, state), Reader.advance_cursor(cursor, [entry])}

  # Only kept events change what an agent is doing, so activity is a fold of the log.
  defp change(settings, log, {:kept, event}, time, span) do
    {before, current} =
      Heads.update(settings.heads, {:activity, log},
        initial: Checkpoint.new(),
        with: &advance(settings, log, event, &1)
      )

    :ok = Checkpoint.save(settings.activity, log, before: before, current: current)
    publish_change(settings, log, {before, current}, time, span)
  end

  defp change(_settings, _log, _not_kept, _time, _span), do: :ok

  defp publish_change(_settings, _log, {{_before, same}, {_after, same}}, _time, _span), do: :ok

  defp publish_change(settings, log, {_before, {_sequence, activity}}, time, span) do
    Subscribers.publish(
      settings.group,
      log,
      activity_changed(settings, log, activity, time, span)
    )
  end

  # The cache holds the activity with the last sequence it folded. Another node can write to the
  # log too, for example when an agent moves, so a gap is read from the log.
  defp advance(settings, log, event, {sequence, activity} = cached) do
    if Log.sequence(event) == sequence + 1,
      do: {sequence + 1, Activity.handle_event(event, activity)},
      else: catch_up(settings, log, cached)
  end

  defp load(settings, log) do
    {_before, {_sequence, activity}} =
      Heads.update(settings.heads, {:activity, log},
        initial: Checkpoint.new(),
        with: &catch_up(settings, log, &1)
      )

    activity
  end

  defp catch_up(settings, log, {sequence, _activity} = cached) do
    case Reader.entries(settings, log, after: sequence, limit: 1) do
      [] ->
        cached

      [_newer] ->
        settings.activity
        |> Checkpoint.read(log)
        |> Checkpoint.later(cached)
        |> fold_after(settings, log)
    end
  end

  defp fold_after({sequence, _activity} = checkpoint, settings, log) do
    settings
    |> Reader.all(log, after: sequence)
    |> Enum.reduce(checkpoint, &take/2)
  end

  defp take({_log, sequence, %{"type" => "wardrik.events.dropped"}}, _checkpoint),
    do: {sequence, Activity.init([])}

  defp take({_log, sequence, event}, {_sequence, activity}),
    do: {sequence, Activity.handle_event(event, activity)}

  defp activity_changed(settings, {agent, _conversation} = log, activity, time, span) do
    CloudEvent.new("activity.changed",
      subject: CloudEvent.subject(agent),
      data: %{"activity" => activity},
      deployment: settings.deployment,
      log: log,
      time: time,
      span: span
    )
  end

  defp keep(settings, log, cloud_event) do
    settings.retries
    |> Retry.run(fn -> write_event(settings, log, cloud_event) end,
      transient: &transient/1,
      announce: &announce(log, cloud_event, &1)
    )
    |> take_answer()
    |> publish_kept(settings, log, cloud_event)
  end

  defp write_event(settings, log, cloud_event),
    do:
      Log.append(settings.store, log, cloud_event, heads: settings.heads, search: settings.search)

  defp transient({:error, :conflict}), do: nil
  defp transient({:error, reason}), do: reason
  defp transient({:ok, _sequenced}), do: nil

  defp announce(log, cloud_event, retry) do
    Logger.warning(
      "Retrying to keep #{cloud_event["type"]} for #{inspect(log)} in #{retry.wait_ms} ms, try #{retry.attempt} of #{retry.attempts}: #{inspect(retry.reason)}"
    )
  end

  defp take_answer({:ok, answer}), do: answer
  defp take_answer({:spent, answer, _tries}), do: answer

  defp publish_kept({:ok, sequenced}, settings, log, _cloud_event) do
    Subscribers.publish(settings.group, log, sequenced)
    {:kept, sequenced}
  end

  defp publish_kept({:error, reason}, settings, log, cloud_event) do
    Logger.error("Couldn't keep #{cloud_event["type"]} for #{inspect(log)}: #{inspect(reason)}")
    Subscribers.publish(settings.group, log, cloud_event)
  end

  defp settings(events) do
    heads = Module.concat(events, "Heads")
    Heads.settings(heads)
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "#{inspect(events)} isn't started. Add {Wardrik.EventLog, name: #{inspect(events)}, store: store} to your supervision tree, ahead of what uses it.",
              __STACKTRACE__
  end

  defp after_cursor(nil), do: {:ok, %{}}
  defp after_cursor(text), do: Cursor.decode(text)

  defp log(agent) when is_binary(agent), do: {agent, nil}
  defp log({_agent, _conversation} = log), do: log

  defp stream_cursor(nil), do: {:ok, nil}
  defp stream_cursor(text), do: Cursor.decode(text)
end
