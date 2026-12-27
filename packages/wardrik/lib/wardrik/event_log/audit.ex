defmodule Wardrik.EventLog.Audit do
  @moduledoc false

  alias Wardrik.EventLog.CloudEvent
  alias Wardrik.EventLog.Encoder.Value
  alias Wardrik.EventLog.Log
  alias Wardrik.EventLog.Reader

  @log {"audit", nil}

  @doc "Writes `change`, a `{type, subject, data}`, with its `:actor` and `:assumed_by`."
  @spec record(map(), {String.t(), String.t(), map()}, keyword()) ::
          {:ok, CloudEvent.t()} | {:error, term()}
  def record(settings, {type, subject, data}, opts) do
    data =
      data
      |> Value.put("actor", Value.principal(opts[:actor]))
      |> Value.put("assumed_by", assume_by(opts[:assumed_by]))

    event =
      CloudEvent.new(type,
        subject: subject,
        data: data,
        source: CloudEvent.audit_source(settings.deployment),
        deployment: settings.deployment,
        time: DateTime.utc_now(),
        span: opts[:span]
      )

    Log.append(settings.audit, @log, event, heads: settings.heads, search: settings.search)
  end

  @doc "Returns up to `limit` changes after the sequence number `at`, and the sequence number of the last one."
  @spec page(map(), non_neg_integer(), pos_integer()) :: {[CloudEvent.t()], non_neg_integer()}
  def page(settings, at, limit) do
    settings
    |> reading()
    |> Reader.entries(@log, after: at, limit: limit)
    |> Enum.map_reduce(at, fn {_log, sequence, event}, _at -> {event, sequence} end)
  end

  @doc """
  Returns up to `limit` changes before the sequence number `before`, or from the end for `nil`, newest
  first, and the sequence number that the next page reads before.
  """
  @spec page_back(map(), non_neg_integer() | nil, pos_integer()) ::
          {[CloudEvent.t()], non_neg_integer()}
  def page_back(settings, before, limit) do
    {entries, cursor} =
      settings
      |> reading()
      |> Reader.page_back([@log], before: end_before(before), limit: limit)

    events = Enum.map(entries, fn {_log, _sequence, event} -> event end)
    {events, Map.get(cursor, @log, 0) + 1}
  end

  defp end_before(nil), do: nil
  defp end_before(sequence), do: %{@log => sequence - 1}

  defp reading(settings) do
    %{
      store: settings.audit,
      heads: settings.heads,
      search: settings.search,
      deployment: settings.deployment,
      source: CloudEvent.audit_source(settings.deployment),
      subject: "audit"
    }
  end

  defp assume_by([_principal | _principals] = principals),
    do: Enum.map(principals, &Value.principal/1)

  defp assume_by(_nobody), do: nil
end
