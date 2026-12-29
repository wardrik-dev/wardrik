defmodule WardrikCore.Configure do
  @moduledoc """
  Gives an agent its model, instructions and tools again after your app restarts.

  An agent saves its conversation, and the turn that it was in. It doesn't save its settings,
  because your code decides them, and a new release may change them. When an agent loads, it asks
  your module for its settings by its ID, in the same way that a web app loads a user's record at
  the start of a request. Your module can read them from your database:

      {WardrikCore, backend: backend, configure: {MyApp.AgentConfig, []}}

      defmodule MyApp.AgentConfig do
        @behaviour WardrikCore.Configure

        @impl true
        def configure({agent_id, _conversation}, _opts) do
          case MyApp.Agents.definition(agent_id) do
            nil -> :none
            definition -> {:ok, [model: definition.model, instructions: definition.prompt]}
          end
        end
      end

  An agent with no settings to load waits, its queue kept, until `WardrikCore.start_agent/2` or
  `WardrikCore.configure/2` gives it some. Meanwhile it asks `configure/2` again: after one second,
  then twice as long each time, up to every ten minutes. So an agent whose settings couldn't be read
  for a moment, for example while a database was busy, gets them without waiting for a start.
  """

  @doc """
  Returns `WardrikCore.start_agent/2`'s options for the agent `key`, but `:agent_id` and
  `:conversation`, or `:none`.
  """
  @callback configure(WardrikCore.key(), opts :: term()) :: {:ok, keyword()} | :none
end
