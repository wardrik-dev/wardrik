defmodule WardrikComputer.Sweep do
  @moduledoc false
  use GenServer

  require Logger

  @spec children(map()) :: [Supervisor.child_spec() | {module(), term()}]
  def children(%{sweep: :infinity}), do: []
  def children(%{unused: :infinity, storage: nil}), do: []

  def children(settings) do
    tasks = Module.concat(settings.name, Tasks)
    [{Task.Supervisor, name: tasks}, {__MODULE__, {settings, tasks}}]
  end

  @spec start_link({map(), atom()}) :: GenServer.on_start()
  def start_link(state), do: GenServer.start_link(__MODULE__, state)

  @spec run(map()) :: {:ok, [String.t()]} | {:error, String.t()}
  def run(%{unused: :infinity}), do: {:ok, []}

  def run(%{adapter: {module, opts}} = settings) do
    before = DateTime.add(DateTime.utc_now(), -settings.unused, :millisecond)

    with {:ok, entries} <- module.list(opts) do
      removed =
        for entry <- entries,
            DateTime.before?(entry.used_at, before),
            :ok <- [module.delete(entry.id, opts)],
            do: entry.id

      :telemetry.execute([:wardrik_computer, :sweep], %{removed: length(removed)}, %{
        computers: settings.name,
        removed: removed
      })

      {:ok, removed}
    end
  end

  @doc "Deletes the shared files that were kept long enough. Returns how many."
  @spec delete_shared(map()) :: {:ok, non_neg_integer()} | {:error, String.t()}
  def delete_shared(%{storage: nil}), do: {:ok, 0}
  def delete_shared(%{storage: {module, opts}}), do: module.delete_expired(opts)

  @impl GenServer
  def init(state), do: {:ok, state, {:continue, :sweep}}

  @impl GenServer
  def handle_continue(:sweep, state), do: sweep(state)

  @impl GenServer
  def handle_info(:sweep, state), do: sweep(state)

  defp sweep({settings, tasks} = state) do
    {:ok, _task} = Task.Supervisor.start_child(tasks, fn -> sweep_all(settings) end)
    Process.send_after(self(), :sweep, settings.sweep)
    {:noreply, state}
  end

  defp sweep_all(settings) do
    settings
    |> run()
    |> report("Unused computers")

    settings
    |> delete_shared()
    |> report("Old shared files")
  end

  defp report({:ok, _removed}, _what), do: :ok

  defp report({:error, message}, what),
    do: Logger.warning("#{what} couldn't be deleted: #{message}")
end
