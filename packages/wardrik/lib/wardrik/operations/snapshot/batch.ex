defmodule Wardrik.Operations.Snapshot.Batch do
  @moduledoc """
  The stored records that a list of agents' summaries needs, read together. The number of reads is
  the same for one agent as for many.

  `Wardrik.Agents.list/2` returns those summaries: see [Operations](operations.md).

    * `:definitions` - the agents' definitions, by ID.
    * `:names` - the names that people see for the agents, by ID.
    * `:activities` - what each agent and conversation is doing, by its key.
    * `:standings` - the status of each agent and conversation, by its key.
    * `:next_runs` - when each agent's next scheduled trigger runs, by ID.
    * `:spent` - what each agent spent today, by ID.
  """

  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot

  @enforce_keys [:definitions, :names, :activities, :standings, :next_runs, :spent]
  defstruct [:definitions, :names, :activities, :standings, :next_runs, :spent]

  @type t() :: %__MODULE__{
          definitions: %{String.t() => map()},
          names: %{String.t() => String.t()},
          activities: %{Running.key() => map()},
          standings: %{Running.key() => map()},
          next_runs: %{String.t() => DateTime.t()},
          spent: %{String.t() => %{String.t() => number()}}
        }

  @doc "Reads what the summaries of `keys` need."
  @spec read(Wardrik.t(), [Running.key()]) :: t()
  def read(wardrik, keys) do
    ids =
      keys
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()

    events = Wardrik.events(wardrik)
    triggers = Wardrik.triggers(wardrik)
    activities = Wardrik.EventLog.activities(events, keys)
    definitions = Wardrik.Definitions.fetch_many(wardrik, ids)

    %__MODULE__{
      definitions: definitions,
      names: Wardrik.Resolution.read_display_names(wardrik, definitions),
      activities: activities,
      standings: Snapshot.list_standings(wardrik, activities),
      next_runs: Wardrik.Triggers.next_runs(triggers, ids),
      spent: Wardrik.Spending.by_agent(wardrik, ids)
    }
  end
end
