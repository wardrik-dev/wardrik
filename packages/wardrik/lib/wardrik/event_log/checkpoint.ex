defmodule Wardrik.EventLog.Checkpoint do
  @moduledoc false

  @behaviour Wardrik.Format

  alias Wardrik.EventLog.Activity
  alias Wardrik.EventLog.Log

  require Logger

  @every 100

  @typedoc "`{sequence, activity}`: the activity after folding the log through `sequence`."
  @type t() :: {non_neg_integer(), map()}

  @doc "Returns the checkpoint before any event."
  @spec new() :: t()
  def new, do: {0, Activity.init([])}

  @doc """
  Returns the log's saved checkpoint, or `new/0` when none is saved. A node that never folded the
  log folds only the events after it, so its first write doesn't read the whole log.
  """
  @spec read(Wardrik.Store.t(), Wardrik.EventLog.log()) :: t()
  def read(store, log) do
    case Wardrik.Store.get(store, key(log)) do
      nil -> new()
      checkpoint -> checkpoint
    end
  end

  @doc """
  Saves `current` when folding from `before` to `current` passed a multiple of #{@every}. Returns
  `:ok`, also when the store fails, because a later checkpoint or a longer fold makes up for it.
  """
  @spec save(Wardrik.Store.t(), Wardrik.EventLog.log(), before: t(), current: t()) :: :ok
  def save(store, log, args) do
    {before, _activity} = Keyword.fetch!(args, :before)
    {sequence, _activity} = current = Keyword.fetch!(args, :current)
    put_passed(store, log, current, div(before, @every) < div(sequence, @every))
  end

  defp put_passed(_store, _log, _current, false), do: :ok

  defp put_passed(store, log, current, true) do
    case Wardrik.Store.put(store, key(log), current) do
      {:ok, _vsn} ->
        :ok

      {:error, reason} ->
        Logger.warning("Couldn't save the activity of #{inspect(log)}: #{inspect(reason)}")
    end
  end

  @doc "Removes the log's checkpoint. Returns `:ok`, also when none is saved."
  @spec delete(Wardrik.Store.t(), Wardrik.EventLog.log()) :: :ok | {:error, term()}
  def delete(store, log), do: Wardrik.Store.delete(store, key(log))

  @doc "Returns whichever of `a` and `b` folded further."
  @spec later(t(), t()) :: t()
  def later({a, _activity} = checkpoint, {b, _other}) when a >= b, do: checkpoint
  def later(_checkpoint, other), do: other

  defp key(log), do: "activity/" <> Log.path(log)

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump({sequence, activity}), do: %{"sequence" => sequence, "activity" => activity}

  @impl Wardrik.Format
  def load(1, %{"sequence" => sequence, "activity" => activity}),
    do: {:ok, {sequence, activity}}
end
