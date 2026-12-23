defmodule Wardrik.Workflows.Keeper do
  @moduledoc false

  use Task, restart: :transient

  alias Wardrik.Workflows.Records

  @doc """
  Starts a task that sets up the triggers of every workflow, then carries on every run that was
  running.
  """
  @spec start_link(Wardrik.t()) :: {:ok, pid()}
  def start_link(%Wardrik{} = wardrik), do: Task.start_link(__MODULE__, :carry_on, [wardrik])

  @doc "Starts the server of every run still running, unless it's started somewhere."
  @spec carry_on(Wardrik.t()) :: :ok
  def carry_on(wardrik) do
    :ok = Wardrik.Operations.Workflows.sync_triggers(wardrik)

    wardrik
    |> Records.running()
    |> Enum.each(&Wardrik.Workflows.Engine.carry_on(wardrik, &1))
  end
end
