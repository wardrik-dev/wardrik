defmodule Wardrik.EventLog.Tail do
  @moduledoc false

  alias Wardrik.EventLog.Cursor
  alias Wardrik.EventLog.Log
  alias Wardrik.EventLog.Reader
  alias Wardrik.EventLog.Subscribers

  @page 500

  @doc """
  Streams `{event, cursor}` after the cursor `:after`, of the `:types` given or `:all`. With `nil`
  for `:after`, starts at what's written next.

  An event that arrives right after the last one passed on is passed on as it came, without a
  read. The log is read from the last one passed on after a gap, for example when another node
  wrote to the log, and when a later event arrived before this one.

      Wardrik.EventLog.Tail.stream(settings, ["agt_1"], after: nil, types: :all)
  """
  @spec stream(map(), Wardrik.EventLog.resources(),
          after: Cursor.t() | nil,
          types: [String.t()] | :all
        ) ::
          Enumerable.t()
  def stream(settings, resources, args) do
    cursor = Keyword.fetch!(args, :after)
    types = Keyword.fetch!(args, :types)

    fn -> open(settings, resources, cursor) end
    |> Stream.resource(&next/1, &close/1)
    |> Stream.filter(fn {event, _cursor} -> takes?(types, event["type"]) end)
  end

  defp open(settings, resources, cursor) do
    :ok = Subscribers.subscribe(settings.group, resources)
    {replay, positions} = start(settings, resources, cursor)

    %{
      settings: settings,
      resources: resources,
      replay: replay,
      positions: positions,
      seen: %{}
    }
  end

  defp start(settings, resources, nil), do: {[], Reader.head(settings, resources)}

  defp start(settings, resources, cursor),
    do: {Reader.list_covered_logs(settings.store, resources), cursor}

  defp next(%{replay: [log | logs]} = tail) do
    case read(tail, log) do
      {[], tail} -> next(%{tail | replay: logs})
      read -> read
    end
  end

  defp next(%{replay: []} = tail) do
    receive do
      {Wardrik.EventLog, log, event} -> arrive(tail, log, event)
    end
  end

  defp arrive(tail, log, %{"sequence" => _sequence} = event) do
    sequence = Log.sequence(event)
    seen = Map.update(tail.seen, log, sequence, &max(&1, sequence))
    ahead = sequence - Map.get(tail.positions, log, 0)
    latest? = Map.fetch!(seen, log) == sequence
    take_arrived(ahead, latest?, %{tail | seen: seen}, log, event)
  end

  defp arrive(tail, _log, live), do: {[{live, tail.positions}], tail}

  defp take_arrived(1, true, tail, log, event) do
    {entry, tail} = pass_entry({log, Log.sequence(event), event}, tail)
    {[entry], tail}
  end

  defp take_arrived(ahead, _latest?, tail, log, _event) when ahead >= 1,
    do: catch_up(tail, log, [])

  defp take_arrived(_behind, _latest?, tail, _log, _event), do: {[], tail}

  defp catch_up(tail, log, taken) do
    case read(tail, log) do
      {[], tail} -> {taken, tail}
      {read, tail} -> catch_up(tail, log, taken ++ read)
    end
  end

  defp read(tail, log) do
    tail.settings
    |> Reader.entries(log, after: Map.get(tail.positions, log, 0), limit: @page)
    |> Enum.map_reduce(tail, &pass_entry/2)
  end

  defp pass_entry({_log, _sequence, event} = entry, tail) do
    positions = Reader.advance_cursor(tail.positions, [entry])
    {{event, positions}, %{tail | positions: positions}}
  end

  defp close(tail) do
    :ok = unsubscribe(tail)
    flush()
  end

  # Events that have stopped took their subscribers with them.
  defp unsubscribe(tail) do
    Subscribers.unsubscribe(tail.settings.group, tail.resources)
  rescue
    ArgumentError -> :ok
  catch
    :exit, _reason -> :ok
  end

  defp flush do
    receive do
      {Wardrik.EventLog, _log, _event} -> flush()
    after
      0 -> :ok
    end
  end

  defp takes?(_types, "wardrik.events.dropped"), do: true
  defp takes?(:all, _type), do: true
  defp takes?(types, type), do: type in types
end
