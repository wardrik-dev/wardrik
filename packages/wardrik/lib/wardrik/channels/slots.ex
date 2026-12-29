defmodule Wardrik.Channels.Slots do
  @moduledoc """
  Supervises the channels added while Wardrik runs, each in a `Wardrik.Channels.Slot`.

  `Wardrik.Channels` adds channels, and [Chat apps](chat.md) introduces them.

  As it starts, it starts each channel that Wardrik's `:added_channels` function returns, so the
  added channels come back after it restarts. A slot from before the restart can still be stopping,
  so it waits for that slot to stop first. A channel that doesn't start is logged and left out, and
  the others start.
  """

  use DynamicSupervisor

  alias Wardrik.Channels.Slot

  require Logger

  @stopping 10_000

  @doc "Starts it, then the channels `wardrik.added_channels` returns."
  @spec start_link(Wardrik.t()) :: Supervisor.on_start()
  def start_link(wardrik) do
    with {:ok, slots} <- DynamicSupervisor.start_link(__MODULE__, [], name: name(wardrik.name)) do
      Enum.each(wardrik.added_channels.(), &start_channel(wardrik, &1))
      {:ok, slots}
    end
  end

  @doc "Starts the channel `name` in `wardrik`."
  @spec start_child(Wardrik.t(), {String.t(), {module(), keyword()}}) ::
          DynamicSupervisor.on_start_child()
  def start_child(wardrik, channel),
    do:
      wardrik.name
      |> name()
      |> DynamicSupervisor.start_child({Slot, {wardrik, channel}})

  @doc "Stops the added channel `name` in `instance`. Returns `:error` if none was added."
  @spec stop_child(atom(), String.t()) :: :ok | :error
  def stop_child(instance, name) do
    slots = name(instance)

    with {:ok, pid} <- Slot.whereis(instance, name),
         :ok <- DynamicSupervisor.terminate_child(slots, pid),
         do: :ok,
         else: (_missing -> :error)
  end

  @impl DynamicSupervisor
  def init([]), do: DynamicSupervisor.init(strategy: :one_for_one)

  @doc "Returns no channels: the default of `:added_channels`."
  @spec none() :: []
  def none, do: []

  defp start_channel(wardrik, {name, _channel} = channel) do
    with {:error, {:already_started, old}} <- start_child(wardrik, channel),
         :ok <- await_stop(old) do
      start_channel(wardrik, channel)
    else
      {:ok, _slot} -> :ok
      {:error, why} -> Logger.warning("The channel #{name} didn't start: #{inspect(why)}")
      :timeout -> Logger.warning("The channel #{name} didn't start: it's still running")
    end
  end

  defp await_stop(old) do
    ref = Process.monitor(old)

    receive do
      {:DOWN, ^ref, :process, ^old, _why} -> :ok
    after
      @stopping -> :timeout
    end
  end

  defp name(instance), do: Module.concat(instance, ChannelSlots)
end
