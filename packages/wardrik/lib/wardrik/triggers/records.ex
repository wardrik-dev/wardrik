defmodule Wardrik.Triggers.Records do
  @moduledoc false

  @behaviour Wardrik.Format

  alias Wardrik.Triggers.Clock
  alias Wardrik.Triggers.Conditions
  alias Wardrik.Triggers.Trigger

  @prefix "triggers/"

  @doc """
  Returns the record for trigger `:name` of `:agent_id` and its version, or `nil`.

      Records.lookup(store, agent_id: "agt_digest", name: "daily")
  """
  @spec lookup(Wardrik.Store.t(), agent_id: String.t(), name: String.t()) ::
          {map(), Wardrik.Store.vsn()} | nil
  def lookup(store, args), do: Wardrik.Store.lookup(store, key(args))

  @doc """
  Writes `record` if the stored version is `vsn`. Pass `nil` to create it.

  Returns `{:error, :conflict}` if the version differs.
  """
  @spec put(Wardrik.Store.t(), map(), Wardrik.Store.vsn() | nil) ::
          :ok | {:error, :conflict | term()}
  def put(store, %{"agent_id" => agent_id, "trigger" => %{"name" => name}} = record, vsn) do
    with {:ok, _vsn} <- Wardrik.Store.put(store, key(agent_id, name), record, if_vsn: vsn),
         do: :ok
  end

  @doc "Deletes trigger `:name` of `:agent_id`."
  @spec delete(Wardrik.Store.t(), agent_id: String.t(), name: String.t()) ::
          :ok | {:error, term()}
  def delete(store, args), do: Wardrik.Store.delete(store, key(args))

  @doc "Returns every stored trigger as `{agent_id, name}`."
  @spec all(Wardrik.Store.t()) :: [{String.t(), String.t()}]
  def all(store) do
    store
    |> Wardrik.Store.keys(@prefix)
    |> Enum.map(&parse/1)
  end

  @doc "Returns the trigger names of `agent_id`."
  @spec of(Wardrik.Store.t(), String.t()) :: [String.t()]
  def of(store, agent_id) do
    for key <- Wardrik.Store.keys(store, prefix(agent_id)),
        {^agent_id, name} <- [parse(key)],
        do: name
  end

  @doc "Returns the records of `agent_id`'s triggers, by name."
  @spec records(Wardrik.Store.t(), String.t()) :: [map()]
  def records(store, agent_id),
    do: for({_key, record, _vsn} <- Wardrik.Store.entries(store, prefix(agent_id)), do: record)

  @doc "Returns every stored record."
  @spec records(Wardrik.Store.t()) :: [map()]
  def records(store),
    do: for({_key, record, _vsn} <- Wardrik.Store.entries(store, @prefix), do: record)

  @doc """
  Returns the record's trigger, read with `sources`. A trigger that polls a source missing from
  `sources` returns `{:error, message}`.
  """
  @spec trigger(map(), [{module(), keyword()}]) :: {:ok, Trigger.t()} | {:error, String.t()}
  def trigger(%{"trigger" => fields}, sources), do: Trigger.decode(fields, sources: sources)

  @doc "Returns when the record's last run ended and how it went, or `nil` before its first."
  @spec last_run(map()) :: {DateTime.t(), Trigger.status()} | nil
  def last_run(%{"last_run" => %{"at" => at, "status" => status}}) do
    {:ok, at, _offset} = DateTime.from_iso8601(at)
    {at, String.to_existing_atom(status)}
  end

  def last_run(_record), do: nil

  @doc "Returns `record` with a last run that ended `at`, with `status`."
  @spec put_last_run(map(), DateTime.t(), Trigger.status()) :: map()
  def put_last_run(record, at, status) do
    last_run = %{"at" => DateTime.to_iso8601(at), "status" => Atom.to_string(status)}
    Map.put(record, "last_run", last_run)
  end

  @doc "Returns when the record's trigger was paused and why, or `nil` while it isn't paused."
  @spec read_pause(map()) :: {DateTime.t(), :requested | :failures} | nil
  def read_pause(%{"paused" => %{"at" => at, "reason" => reason}}) do
    {:ok, at, _offset} = DateTime.from_iso8601(at)
    {at, String.to_existing_atom(reason)}
  end

  def read_pause(_record), do: nil

  @doc """
  Returns `record` paused `at`, for `reason`, with no next run. A paused record stays as it is.
  """
  @spec pause(map(), DateTime.t(), :requested | :failures) :: map()
  def pause(%{"paused" => %{}} = record, _at, _reason), do: record

  def pause(record, at, reason) do
    paused = %{"at" => DateTime.to_iso8601(at), "reason" => Atom.to_string(reason)}
    Map.merge(record, %{"next_at" => nil, "paused" => paused})
  end

  @doc "Returns `record` running again from `next_at`, with no failures counted."
  @spec resume(map(), String.t() | nil) :: map()
  def resume(record, next_at) do
    record
    |> Map.delete("paused")
    |> Map.merge(%{"next_at" => next_at, "failures" => 0})
  end

  @doc """
  Returns `record` after a run with `status`: a failed run adds one to its failures in a row, and
  any other run sets them back to none.
  """
  @spec count_run(map(), Trigger.status()) :: map()
  def count_run(record, :failed), do: Map.update(record, "failures", 1, &(&1 + 1))
  def count_run(record, _status), do: Map.put(record, "failures", 0)

  @impl Wardrik.Format
  def version, do: 5

  @impl Wardrik.Format
  def dump(record), do: record

  # Version 1 kept a feed's state as "feeds", before sources other than feeds.
  @impl Wardrik.Format
  def load(1, record) do
    case Map.pop(record, "feeds") do
      {nil, record} -> load(2, record)
      {feeds, record} -> load(2, Map.put(record, "polled", feeds))
    end
  end

  # Version 2 had no pause, and didn't count failed runs.
  def load(2, record), do: load(3, Map.put(record, "failures", 0))

  def load(3, record), do: load(4, Map.update!(record, "trigger", &Conditions.rewrite_trigger/1))

  def load(4, record), do: {:ok, Map.update!(record, "trigger", &drop_instant_zone/1)}

  def load(5, record), do: {:ok, record}

  defp drop_instant_zone(%{"at" => at} = fields) do
    case Clock.parse_at(at) do
      {:ok, {:at, %DateTime{}}} -> Map.delete(fields, "timezone")
      _other -> fields
    end
  end

  defp drop_instant_zone(fields), do: fields

  @doc "Returns the record's next run, or `nil` for a webhook."
  @spec next_at(map()) :: DateTime.t() | nil
  def next_at(%{"next_at" => nil}), do: nil

  def next_at(%{"next_at" => text}) do
    {:ok, next_at, _offset} = DateTime.from_iso8601(text)
    next_at
  end

  @doc """
  Updates the record for trigger `:name` of `:agent_id` with `fun`, and returns the record
  written. Retries on a conflicting write.

      Records.update(store, [agent_id: "agt_digest", name: "daily"], &Map.put(&1, "polled", %{}))

  Returns `{:error, :not_found}` if there's no record.
  """
  @spec update(Wardrik.Store.t(), [agent_id: String.t(), name: String.t()], (map() -> map())) ::
          {:ok, map()} | {:error, term()}
  def update(store, args, fun) do
    case lookup(store, args) do
      nil ->
        {:error, :not_found}

      {record, vsn} ->
        updated = fun.(record)

        case put(store, updated, vsn) do
          :ok -> {:ok, updated}
          {:error, :conflict} -> update(store, args, fun)
          error -> error
        end
    end
  end

  defp key(args), do: key(Keyword.fetch!(args, :agent_id), Keyword.fetch!(args, :name))
  defp key(agent_id, name), do: prefix(agent_id) <> name
  defp prefix(agent_id), do: @prefix <> URI.encode_www_form(agent_id) <> "/"

  defp parse(@prefix <> rest) do
    [agent_id, name] = String.split(rest, "/", parts: 2)
    {URI.decode_www_form(agent_id), name}
  end
end
