defmodule Wardrik.FailureStore do
  @moduledoc """
  Keeps each failure that `Wardrik.Reason` had no words for, by the key its message gave, so that
  `failures.get` can read it.

  `Wardrik.Reason` writes the messages that people see when a run fails. [Events](events.md) shows
  where failures appear.

    * It listens for `:telemetry`'s `[:wardrik, :reason, :unknown]` and keeps the reason as text:
      shortened, with values that look like secrets removed, such as tokens, passwords, API keys,
      the credentials in a URL, and `Authorization` headers.
    * It keeps a failure for an hour, and at most 500 failures, dropping the oldest first. It
      keeps them in memory on its own node, so a restart forgets them.
    * Each Wardrik on a node keeps every failure on that node, since a reason doesn't say which
      Wardrik it came from.
    * If it crashes, it restarts with no failures, and nothing else restarts with it.
  """

  use GenServer

  @event [:wardrik, :reason, :unknown]
  @kept :timer.hours(1)
  @prune :timer.minutes(1)
  @most 500
  @longest 4000
  @shown [limit: 50, printable_limit: 500, width: 98]

  @secret_pairs ~r/(?i)("?[\w-]*(?:authorization|api[_-]?key|token|secret|password|cookie|credential)[\w-]*"?\s*(?:=>|:)\s*)"(?:[^"\\]|\\.)*"/
  @secret_params ~r/(?i)([?&][\w-]*(?:token|key|secret|signature|sig|password)[\w-]*=)[^&"\s]+/
  @url_credentials ~r/(:\/\/)[^\/@\s"]+@/
  @bearer ~r/(?i)(bearer\s+)[A-Za-z0-9._~+\/=-]+/
  @known_secrets ~r/\b(?:sk|xox[abpr]|xapp|ghp|gho|ghs|ghu|github_pat|wdk)[-_][A-Za-z0-9_-]{8,}/

  @doc "Starts the store for the Wardrik `wardrik`."
  @spec start_link(Wardrik.t()) :: GenServer.on_start()
  def start_link(wardrik) do
    name = name(wardrik.name)
    GenServer.start_link(__MODULE__, name, name: name)
  end

  @doc "Returns the name of the store, and of its table, for the Wardrik named `instance`."
  @spec name(atom()) :: atom()
  def name(instance), do: Module.concat(instance, FailureStore)

  @doc """
  Returns the failure kept as `key` on this node in the shape that `failures.get` answers, or
  `:error` when there's none, for example while the store restarts.
  """
  @spec fetch(atom(), String.t()) :: {:ok, map()} | :error
  def fetch(instance, key) do
    instance
    |> name()
    |> :ets.whereis()
    |> lookup(key)
  end

  defp lookup(:undefined, _key), do: :error

  defp lookup(table, key) do
    case :ets.lookup(table, key) do
      [{^key, _kept, at, reason}] -> {:ok, %{"key" => key, "at" => at, "reason" => reason}}
      [] -> :error
    end
  end

  @doc false
  @spec handle_event([atom()], map(), map(), atom()) :: :ok
  def handle_event(_event, _measurements, %{key: key, reason: reason}, table) do
    if :ets.info(table, :size) < @most * 2 do
      kept = System.monotonic_time(:millisecond)

      at =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.to_iso8601()

      text = describe(reason)
      :ets.insert(table, {key, kept, at, text})
    end

    :ok
  end

  @impl GenServer
  def init(table) do
    Process.flag(:trap_exit, true)
    ^table = :ets.new(table, [:named_table, :public, :set, read_concurrency: true])
    :ok = attach(table)
    schedule_prune()
    {:ok, table}
  end

  @impl GenServer
  def handle_info(:prune, table) do
    prune(table)
    schedule_prune()
    {:noreply, table}
  end

  @impl GenServer
  def terminate(_reason, table), do: :telemetry.detach({__MODULE__, table})

  defp attach(table) do
    handler = {__MODULE__, table}
    _detached = :telemetry.detach(handler)
    :telemetry.attach(handler, @event, &__MODULE__.handle_event/4, table)
  end

  defp schedule_prune, do: Process.send_after(self(), :prune, @prune)

  defp prune(table) do
    oldest = System.monotonic_time(:millisecond) - @kept
    _dropped = :ets.select_delete(table, [{{:_, :"$1", :_, :_}, [{:<, :"$1", oldest}], [true]}])
    drop_beyond_most(table)
  end

  defp drop_beyond_most(table) do
    extra = :ets.info(table, :size) - @most

    if extra > 0 do
      table
      |> :ets.tab2list()
      |> Enum.sort_by(fn {_key, kept, _at, _reason} -> kept end)
      |> Enum.take(extra)
      |> Enum.each(fn {key, _kept, _at, _reason} -> :ets.delete(table, key) end)
    end
  end

  defp describe(reason) do
    reason
    |> inspect(@shown)
    |> String.slice(0, @longest)
    |> String.replace(@secret_pairs, ~s(\\1"[removed]"))
    |> String.replace(@secret_params, "\\1[removed]")
    |> String.replace(@url_credentials, "\\1[removed]@")
    |> String.replace(@bearer, "\\1[removed]")
    |> String.replace(@known_secrets, "[removed]")
  end
end
