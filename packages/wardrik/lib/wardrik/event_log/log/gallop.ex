defmodule Wardrik.EventLog.Log.Gallop do
  @moduledoc false

  alias Wardrik.EventLog.Log

  @doc """
  Returns the sequence number of the log's last event, for a store whose adapter can't find its
  greatest key. If every event was dropped, returns the last dropped one's.

  The search reads one key at a time: it doubles its step until a number has no event, then halves
  the gap. It starts from the last event this node kept in the log, which the table `heads`
  holds, so a log this node writes to takes two reads, however long it is. Another node may have
  written after it, for example when an agent moves, so the search still reads on from there.
  """
  @spec last(Wardrik.Store.t(), Wardrik.EventLog.log(), :ets.table()) :: non_neg_integer()
  def last(store, log, heads) do
    kept = read_kept(heads, store, log)
    oldest = Log.oldest(store, log)
    gallop(store, log, max(oldest - 1, kept), 1)
  end

  @doc "Keeps `sequence` in the table `heads` as the last event this node kept in the log."
  @spec keep(:ets.table(), Wardrik.Store.t(), Wardrik.EventLog.log(), pos_integer()) :: :ok
  def keep(heads, store, log, sequence) do
    true = :ets.insert(heads, {build_kept_key(store, log), sequence})
    :ok
  end

  @doc "Returns the key under which the table `heads` holds the last event this node kept in the log."
  @spec build_kept_key(Wardrik.Store.t(), Wardrik.EventLog.log()) :: term()
  def build_kept_key(store, log), do: {:kept, store.scope, log}

  defp read_kept(heads, store, log) do
    case :ets.lookup(heads, build_kept_key(store, log)) do
      [{_key, sequence}] -> sequence
      [] -> 0
    end
  end

  defp gallop(store, log, known, step) do
    if written?(store, log, known + step),
      do: gallop(store, log, known + step, step * 2),
      else: bisect(store, log, known, known + step)
  end

  defp bisect(_store, _log, known, missing) when missing - known <= 1, do: known

  defp bisect(store, log, known, missing) do
    middle = div(known + missing, 2)

    if written?(store, log, middle),
      do: bisect(store, log, middle, missing),
      else: bisect(store, log, known, middle)
  end

  defp written?(store, log, sequence), do: Wardrik.Store.get(store, Log.key(log, sequence)) != nil
end
