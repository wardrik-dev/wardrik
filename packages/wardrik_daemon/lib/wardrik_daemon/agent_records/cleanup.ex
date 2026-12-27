defmodule WardrikDaemon.AgentRecords.Cleanup do
  @moduledoc """
  Removes an agent's record once the agent is forgotten, whichever way it was forgotten: through
  the HTTP API, the `wardrik` command, MCP or an agent's tools. The daemon gives it to Wardrik as a
  `Wardrik.Sink`, so it gets each `wardrik.agent.forgotten` change the audit records.

      sinks: [{WardrikDaemon.AgentRecords.Cleanup, store: store}]
  """

  @behaviour Wardrik.Sink

  alias WardrikDaemon.AgentRecords

  @impl Wardrik.Sink
  def handle_event(%Wardrik.Event{type: "wardrik.agent.forgotten", data: data}, opts) do
    store = Keyword.fetch!(opts, :store)
    id = get_in(data, ["agent", "id"])

    with {:ok, record} <- AgentRecords.fetch(store, id),
         do: AgentRecords.delete(store, record)
  end

  def handle_event(_event, _opts), do: :ok
end
