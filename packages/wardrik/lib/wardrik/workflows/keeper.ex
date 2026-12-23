defmodule Wardrik.Workflows.Keeper do
  @moduledoc false

  use Task, restart: :transient

  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run

  @doc """
  Starts a task that sets up the triggers of every workflow, then carries on every run that was
  running.
  """
  @spec start_link(Wardrik.t()) :: {:ok, pid()}
  def start_link(%Wardrik{} = wardrik), do: Task.start_link(__MODULE__, :carry_on, [wardrik])

  @doc """
  Starts the server of every run still running, unless it's started somewhere, and has the group
  of every pending run decide whether it starts.
  """
  @spec carry_on(Wardrik.t()) :: :ok
  def carry_on(wardrik) do
    :ok = Wardrik.Operations.Workflows.sync_triggers(wardrik)

    wardrik
    |> Records.running()
    |> Enum.map(&Records.get(wardrik, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.each(&resume(wardrik, &1))
  end

  defp resume(wardrik, %Run{status: :pending} = run), do: Engine.settle(wardrik, run)
  defp resume(wardrik, %Run{id: id}), do: Engine.carry_on(wardrik, id)
end
