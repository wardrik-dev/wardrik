defmodule Wardrik.Channels.Slot do
  @moduledoc """
  Runs one channel added while Wardrik runs, and holds its name in the instance's registry with
  its adapter and options, so that `Wardrik.Channels.fetch/2` finds it. The name is free again
  once the channel stops, even before the registry forgets it.

  `Wardrik.Channels` adds channels, and [Chat apps](chat.md) introduces them.

  It supervises the adapter's process, which reads the channel's secrets each time it starts. A
  channel that gives up stays stopped, so it takes down no other channel: add it again to start it.
  """

  use Supervisor, restart: :transient

  alias Wardrik.Instance

  @doc """
  Starts the channel and holds its name. Returns `{:error, {:already_started, pid}}` if a channel
  added before holds it.
  """
  @spec start_link({Wardrik.t(), {String.t(), {module(), keyword()}}}) :: Supervisor.on_start()
  def start_link({wardrik, {name, channel}} = slot) do
    via = {:via, Registry, {Instance.registry(wardrik.name), key(name), channel}}
    Supervisor.start_link(__MODULE__, slot, name: via)
  end

  @doc "Returns the channel `name` that was added to `instance`, or `:error`."
  @spec fetch(atom(), String.t()) :: {:ok, {module(), keyword()}} | :error
  def fetch(instance, name) do
    case lookup(instance, name) do
      [{_pid, channel}] -> {:ok, channel}
      [] -> :error
    end
  end

  @doc "Returns the process of the channel `name` that was added to `instance`, or `:error`."
  @spec whereis(atom(), String.t()) :: {:ok, pid()} | :error
  def whereis(instance, name) do
    case lookup(instance, name) do
      [{pid, _channel}] -> {:ok, pid}
      [] -> :error
    end
  end

  @impl Supervisor
  def init({wardrik, {name, {module, opts}}}) do
    adapter =
      opts
      |> Keyword.merge(
        server: Wardrik,
        wardrik: wardrik.name,
        channel: name,
        store: wardrik.store
      )
      |> module.child_spec()
      |> Supervisor.child_spec(id: {Wardrik.Channel, name})
      |> Map.put(:start, {__MODULE__, :start_adapter, [wardrik, {name, {module, opts}}]})

    Supervisor.init([adapter], strategy: :one_for_one)
  end

  @doc false
  @spec start_adapter(Wardrik.t(), {String.t(), {module(), keyword()}}) :: Supervisor.on_start()
  def start_adapter(wardrik, {name, {module, opts}}) do
    options = Wardrik.Operations.Channels.options(wardrik, name, opts)
    %{start: {start_module, start_function, arguments}} = module.child_spec(options)
    apply(start_module, start_function, arguments)
  end

  defp lookup(instance, name) do
    instance
    |> Instance.registry()
    |> Registry.lookup(key(name))
    |> Enum.filter(fn {pid, _channel} -> Process.alive?(pid) end)
  end

  defp key(name), do: {Wardrik.Channel, name}
end
