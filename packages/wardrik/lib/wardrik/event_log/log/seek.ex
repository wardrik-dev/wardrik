defmodule Wardrik.EventLog.Log.Seek do
  @moduledoc false

  alias Wardrik.EventLog.Log

  @doc """
  Returns the sequence number of the log's last event, from one read of the store's greatest key
  under the log. If every event was dropped, reads the log's index too and returns the last
  dropped one's.

  The search stops before `:`, the byte after the digits, so it passes over the conversations kept
  under an agent's log whose names start with a letter.
  """
  @spec last(Wardrik.Store.t(), Wardrik.EventLog.log(), :ets.table()) :: non_neg_integer()
  def last(store, log, _heads) do
    prefix = Log.prefix(log)

    store
    |> Wardrik.Store.last(prefix, before: prefix <> ":")
    |> read_sequence(store, log)
  end

  @doc "Keeps nothing: the search reads the store each time."
  @spec keep(:ets.table(), Wardrik.Store.t(), Wardrik.EventLog.log(), pos_integer()) :: :ok
  def keep(_heads, _store, _log, _sequence), do: :ok

  defp read_sequence(nil, store, log), do: Log.oldest(store, log) - 1

  defp read_sequence(key, _store, log) do
    key
    |> String.replace_prefix(Log.prefix(log), "")
    |> String.to_integer()
  end
end
