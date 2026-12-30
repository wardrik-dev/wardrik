defmodule Wardrik.EventLog.Log do
  @moduledoc false

  alias Wardrik.EventLog.CloudEvent
  alias Wardrik.EventLog.Log.Gallop

  @digits 12
  @index "logs/"
  @batch 100
  @settled_ms :timer.minutes(1)
  @lookahead 16
  @logs_at_once 500

  @typedoc """
  How a log's last sequence number is found: `Wardrik.EventLog.Log.Seek` where the store's
  adapter finds its greatest key, `Wardrik.EventLog.Log.Gallop` otherwise.
  """
  @type search() :: Wardrik.EventLog.Log.Seek | Wardrik.EventLog.Log.Gallop

  @doc """
  Returns the search for `store`. The event log chooses it once, when it starts.
  """
  @spec choose_search(Wardrik.Store.t()) :: search()
  def choose_search(store) do
    if Wardrik.Store.last?(store),
      do: Wardrik.EventLog.Log.Seek,
      else: Gallop
  end

  @doc """
  Writes `event` at the log's next sequence number, counted in the table `:heads`. Returns the
  event with its `sequence`.

      Wardrik.EventLog.Log.append(store, {"agt_1", nil}, event, heads: heads, search: search)

  The table `:heads` keeps the log's head once it is loaded, so every writer on this node finds
  it. Each write is one of these cases:

  1. If the store already holds the number, another writer on this node or another took it. The
     write moves the head up to the log's last sequence number in the store, unless the head is
     already past it because other writers on this node hold the numbers between. Then the write
     takes the next number and tries again.
  2. If the store fails the write, the write gives the number back when no other writer on this
     node took a number after it, and returns the error.
  """
  @spec append(Wardrik.Store.t(), Wardrik.EventLog.log(), CloudEvent.t(),
          heads: :ets.table(),
          search: search()
        ) ::
          {:ok, CloudEvent.t()} | {:error, term()}
  def append(store, log, event, args),
    do: handle_append(store, read_ends(args), log, event)

  @doc """
  Returns the sequence number of the log's last event. If every event was dropped, returns the last
  dropped one's.

      Wardrik.EventLog.Log.last(store, {"agt_1", nil}, heads: heads, search: search)
  """
  @spec last(Wardrik.Store.t(), Wardrik.EventLog.log(), heads: :ets.table(), search: search()) ::
          non_neg_integer()
  def last(store, log, args) do
    {heads, search} = read_ends(args)
    search.last(store, log, heads)
  end

  defp read_ends(args), do: {Keyword.fetch!(args, :heads), Keyword.fetch!(args, :search)}

  @doc "Returns the oldest sequence number the log holds. If it holds none, returns the next one it will write."
  @spec oldest(Wardrik.Store.t(), Wardrik.EventLog.log()) :: pos_integer()
  def oldest(store, log) do
    case Wardrik.Store.get(store, index_key(log)) do
      %{"dropped" => dropped} -> dropped + 1
      nil -> 1
    end
  end

  @doc """
  Returns up to `:limit` events after the sequence number `:after`.

      Wardrik.EventLog.Log.read(store, {"agt_1", nil}, after: 0, limit: 100)

  Returns `{:dropped, oldest}` if retention dropped the next one.

  Two writers can take numbers at once, and one write can fail after the other lands. That leaves
  a number with no event. A read stops there while it may still be written, and skips it once the
  event after it, within 16 numbers, is a minute old.
  """
  @spec read(Wardrik.Store.t(), Wardrik.EventLog.log(),
          after: non_neg_integer(),
          limit: non_neg_integer()
        ) ::
          {:ok, [CloudEvent.t()]} | {:dropped, pos_integer()}
  def read(store, log, args) do
    after_sequence = Keyword.fetch!(args, :after)
    limit = Keyword.fetch!(args, :limit)
    oldest = oldest(store, log)

    if after_sequence + 1 < oldest,
      do: {:dropped, oldest},
      else: {:ok, take(store, log, after_sequence + 1, limit)}
  end

  @doc """
  Returns the logs that moved on from the sequence number given with each: a later event was kept, or
  retention dropped one. Reads up to #{@logs_at_once} logs at once.

      Wardrik.EventLog.Log.list_newer(store, [{{"agt_1", nil}, 12}, {{"agt_2", nil}, 0}])
      #=> [{"agt_1", nil}]
  """
  @spec list_newer(Wardrik.Store.t(), [{Wardrik.EventLog.log(), non_neg_integer()}]) ::
          [Wardrik.EventLog.log()]
  def list_newer(store, positions) do
    positions
    |> Enum.chunk_every(@logs_at_once)
    |> Enum.flat_map(&find_newer(store, &1))
  end

  defp find_newer(store, positions) do
    keys =
      Enum.flat_map(positions, fn {log, sequence} ->
        [index_key(log) | next_keys(log, sequence)]
      end)

    found = Wardrik.Store.lookup_many(store, keys)
    for {log, sequence} <- positions, newer?(found, log, sequence), do: log
  end

  defp newer?(found, log, sequence),
    do: dropped?(found[index_key(log)], sequence) or kept?(found, log, sequence)

  defp dropped?({%{"dropped" => dropped}, _vsn}, sequence), do: sequence < dropped
  defp dropped?(nil, _sequence), do: false

  defp kept?(found, log, sequence) do
    log
    |> next_keys(sequence)
    |> Enum.map(&Map.get(found, &1))
    |> read_through()
    |> Enum.any?()
  end

  defp next_keys(log, sequence),
    do: for(next <- (sequence + 1)..(sequence + 1 + @lookahead)//1, do: key(log, next))

  @doc "Returns every log, or the logs of the agent `agent`: its own and its conversations'."
  @spec logs(Wardrik.Store.t(), String.t() | nil) :: [Wardrik.EventLog.log()]
  def logs(store, agent \\ nil)

  def logs(store, nil) do
    store
    |> Wardrik.Store.keys(@index)
    |> Enum.map(&log/1)
  end

  def logs(store, agent) do
    for key <- Wardrik.Store.keys(store, @index <> encode(agent)),
        {^agent, _conversation} = log <- [log(key)],
        do: log
  end

  @doc "Returns a kept event's sequence number."
  @spec sequence(CloudEvent.t()) :: pos_integer()
  def sequence(%{"sequence" => sequence}), do: String.to_integer(sequence)

  @doc """
  Returns the logs of `logs` whose oldest event was written before `cutoff`. Reads up to
  #{@logs_at_once} logs at once.

      Wardrik.EventLog.Log.list_expired(store, [{"agt_1", nil}, {"agt_2", nil}], cutoff)
      #=> [{"agt_1", nil}]
  """
  @spec list_expired(Wardrik.Store.t(), [Wardrik.EventLog.log()], DateTime.t()) ::
          [Wardrik.EventLog.log()]
  def list_expired(store, logs, cutoff) do
    logs
    |> Enum.chunk_every(@logs_at_once)
    |> Enum.flat_map(&find_expired(store, &1, cutoff))
  end

  defp find_expired(store, logs, cutoff) do
    positions = list_dropped(store, logs)
    next = read_oldest(store, positions, 1..1)

    later =
      positions
      |> Enum.reject(fn {log, _dropped} -> Map.has_key?(next, log) end)
      |> then(&read_oldest(store, &1, 2..(@lookahead + 1)))

    for {log, event} <- Enum.concat(next, later), expired?(event, cutoff), do: log
  end

  defp list_dropped(store, logs) do
    keys = Enum.map(logs, &index_key/1)
    found = Wardrik.Store.lookup_many(store, keys)

    for log <- logs,
        {%{"dropped" => dropped}, _vsn} <- [found[index_key(log)]],
        do: {log, dropped}
  end

  defp read_oldest(store, positions, offsets) do
    keys = for {log, dropped} <- positions, offset <- offsets, do: key(log, dropped + offset)
    found = Wardrik.Store.lookup_many(store, keys)

    for {log, dropped} <- positions,
        {event, _vsn} <- [Enum.find_value(offsets, &found[key(log, dropped + &1)])],
        into: %{},
        do: {log, event}
  end

  @doc "Drops the log's events written before `cutoff`."
  @spec trim(Wardrik.Store.t(), Wardrik.EventLog.log(), DateTime.t()) :: :ok | {:error, term()}
  def trim(store, log, cutoff) do
    {dropped, vsn} = lookup_dropped(store, log)

    case expire_through(store, log, dropped, cutoff) do
      ^dropped -> :ok
      last -> drop(store, log, dropped + 1, last, vsn)
    end
  end

  @doc """
  Removes the log's events and its index, so nothing of it is left in `store`. A log with no events
  is removed as well.
  """
  @spec delete(Wardrik.Store.t(), Wardrik.EventLog.log()) :: :ok | {:error, term()}
  def delete(store, log) do
    prefix = prefix(log)

    keys =
      store
      |> Wardrik.Store.keys(prefix)
      |> Enum.filter(&event_key?(&1, prefix))

    with :ok <- Wardrik.Store.delete_many(store, keys),
         do: Wardrik.Store.delete(store, index_key(log))
  end

  defp event_key?(key, prefix) do
    key
    |> String.replace_prefix(prefix, "")
    |> String.match?(~r/\A\d+\z/)
  end

  @doc """
  Returns the keys under which the table `:heads` holds what this node counted of the log: its
  next sequence number and the last sequence number it kept.
  """
  @spec head_keys(Wardrik.Store.t(), Wardrik.EventLog.log()) :: [term()]
  def head_keys(store, log), do: [head_key(store, log), Gallop.build_kept_key(store, log)]

  defp head_key(store, log), do: {store.scope, log}

  defp handle_append(store, {heads, search} = ends, log, event) do
    with {:ok, sequence} <- next(store, ends, log) do
      sequenced = CloudEvent.put_sequence(event, sequence)

      case Wardrik.Store.put(store, key(log, sequence), sequenced, if_vsn: nil) do
        {:ok, _vsn} ->
          :ok = search.keep(heads, store, log, sequence)
          {:ok, sequenced}

        {:error, reason} ->
          retry(reason, store, ends, {log, sequence}, event)
      end
    end
  end

  defp retry(:conflict, store, {heads, search} = ends, {log, _sequence}, event) do
    :ok = advance_head(heads, head_key(store, log), search.last(store, log, heads))
    handle_append(store, ends, log, event)
  end

  defp retry(reason, store, {heads, _search}, {log, sequence}, _event) do
    :ok = give_back(heads, head_key(store, log), sequence)
    {:error, reason}
  end

  defp advance_head(heads, key, last) do
    advanced = {{{:const, key}, last}}
    _replaced = :ets.select_replace(heads, [{{key, :"$1"}, [{:<, :"$1", last}], [advanced]}])
    :ok
  end

  defp give_back(heads, key, sequence) do
    given = {{{:const, key}, sequence - 1}}
    _replaced = :ets.select_replace(heads, [{{key, sequence}, [], [given]}])
    :ok
  end

  defp next(store, {heads, _search} = ends, log) do
    with :ok <- handle_load(store, ends, log),
         do: {:ok, :ets.update_counter(heads, head_key(store, log), 1)}
  end

  defp handle_load(store, {heads, _search} = ends, log) do
    if :ets.member(heads, head_key(store, log)), do: :ok, else: load(store, ends, log)
  end

  defp load(store, {heads, search}, log) do
    with :ok <- create_index(store, log) do
      :ets.insert_new(heads, {head_key(store, log), search.last(store, log, heads)})
      :ok
    end
  end

  defp create_index(store, log) do
    case Wardrik.Store.put(store, index_key(log), %{"dropped" => 0}, if_vsn: nil) do
      {:ok, _vsn} -> :ok
      {:error, :conflict} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp take(store, log, first, limit) do
    keys = for sequence <- first..(first + limit + @lookahead - 1)//1, do: key(log, sequence)
    found = Wardrik.Store.lookup_many(store, keys)

    keys
    |> Enum.map(&Map.get(found, &1))
    |> read_through()
    |> Enum.take(limit)
  end

  defp read_through([]), do: []
  defp read_through([{event, _vsn} | rest]), do: [event | read_through(rest)]

  defp read_through([nil | rest]) do
    if settled?(rest),
      do: read_through(rest),
      else: []
  end

  defp settled?(rest) do
    case Enum.find(rest, &(&1 != nil)) do
      nil -> false
      {%{"time" => time}, _vsn} -> older_than_a_minute?(time)
    end
  end

  defp older_than_a_minute?(time) do
    {:ok, at, _offset} = DateTime.from_iso8601(time)
    DateTime.diff(DateTime.utc_now(), at, :millisecond) > @settled_ms
  end

  defp lookup_dropped(store, log) do
    case Wardrik.Store.lookup(store, index_key(log)) do
      {%{"dropped" => dropped}, vsn} -> {dropped, vsn}
      nil -> {0, nil}
    end
  end

  defp expire_through(store, log, sequence, cutoff) do
    expired =
      store
      |> take(log, sequence + 1, @batch)
      |> Enum.take_while(&expired?(&1, cutoff))

    through = sequence + length(expired)

    if length(expired) == @batch,
      do: expire_through(store, log, through, cutoff),
      else: through
  end

  defp expired?(%{"time" => time}, cutoff) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> DateTime.compare(at, cutoff) == :lt
      _unreadable -> false
    end
  end

  defp expired?(_event, _cutoff), do: false

  defp drop(store, log, first, last, vsn) do
    with {:ok, _vsn} <-
           Wardrik.Store.put(store, index_key(log), %{"dropped" => last}, if_vsn: vsn) do
      keys = Enum.map(first..last//1, &key(log, &1))
      Wardrik.Store.delete_many(store, keys)
    end
  end

  @doc "Returns the key the log keeps the event `sequence` under."
  @spec key(Wardrik.EventLog.log(), non_neg_integer()) :: String.t()
  def key(log, sequence) do
    padded =
      sequence
      |> Integer.to_string()
      |> String.pad_leading(@digits, "0")

    prefix(log) <> padded
  end

  defp index_key(log), do: @index <> path(log)

  @doc "Returns what the keys of the log's events start with."
  @spec prefix(Wardrik.EventLog.log()) :: String.t()
  def prefix(log), do: "events/" <> path(log) <> "/"

  @doc "Returns the log's agent and conversation as one path in the spelling of the log's keys."
  @spec path(Wardrik.EventLog.log()) :: String.t()
  def path({agent, nil}), do: encode(agent)
  def path({agent, conversation}), do: encode(agent) <> "/" <> encode(conversation)

  defp log(@index <> path) do
    segments =
      path
      |> String.split("/")
      |> Enum.map(&URI.decode_www_form/1)

    case segments do
      [agent] -> {agent, nil}
      [agent, conversation] -> {agent, conversation}
    end
  end

  defp encode(id), do: URI.encode_www_form(id)
end
