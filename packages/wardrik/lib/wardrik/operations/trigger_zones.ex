defmodule Wardrik.Operations.TriggerZones do
  @moduledoc false

  use Task, restart: :transient

  alias Wardrik.Definitions
  alias Wardrik.Resolution

  @doc """
  Starts a task that sets the triggers of each agent again when a trigger without a `timezone` of
  its own runs in a zone other than the agent's. A changed `:timezone` or `defaults` then moves
  those triggers to the new zone as Wardrik starts.
  """
  @spec start_link(Wardrik.t()) :: {:ok, pid()}
  def start_link(%Wardrik{} = wardrik), do: Task.start_link(__MODULE__, :sync, [wardrik])

  @doc "Sets the triggers of each agent whose inherited zone changed. See `start_link/1`."
  @spec sync(Wardrik.t()) :: :ok
  def sync(wardrik) do
    triggers = Wardrik.triggers(wardrik)

    triggers
    |> Wardrik.Triggers.agents()
    |> Enum.each(&sync_agent(wardrik, triggers, &1))
  end

  defp sync_agent(wardrik, triggers, id) do
    case Definitions.fetch(wardrik, id) do
      {:ok, definition} -> move_inherited(wardrik, triggers, id, definition)
      :error -> :ok
    end
  end

  defp move_inherited(wardrik, triggers, id, definition) do
    zone = Resolution.timezone(wardrik, definition)
    fields = Map.get(definition, "triggers", [])

    if moved?(triggers, id, fields, zone),
      do: Wardrik.Triggers.put(triggers, id, fields, timezone: zone),
      else: :ok
  end

  defp moved?(triggers, id, fields, zone) do
    inherited =
      for {trigger, index} <- Enum.with_index(fields, 1),
          not Map.has_key?(trigger, "timezone"),
          into: MapSet.new(),
          do: Map.get(trigger, "name", "trigger-#{index}")

    triggers
    |> Wardrik.Triggers.list(id)
    |> Enum.any?(fn {trigger, _next_at} ->
      trigger.name in inherited and trigger.timezone != zone
    end)
  end
end
