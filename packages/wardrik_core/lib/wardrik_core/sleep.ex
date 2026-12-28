defmodule WardrikCore.Sleep do
  @moduledoc """
  Runs before an agent goes to sleep.

  An agent with an `:idle_timeout` goes to sleep after it stays idle that long: it stops, and its
  conversation stays saved. Before it stops, it calls its `:sleep` module, a `{module, opts}`
  tuple, in a task. The agent goes on answering while the task runs, so the task may find it with
  `WardrikCore.whereis/2` and read it, for example with `WardrikCore.context/1`. When the task
  ends, the agent stops if it's still idle, with nothing queued and no turn run since the task
  started. If a message came in meanwhile, the agent answers it and waits another `:idle_timeout`.

      WardrikCore.start_agent(
        agent_id: "support",
        model: "anthropic:claude-haiku-4-5",
        idle_timeout: :timer.minutes(15),
        sleep: {MyApp.Summary, []}
      )

  This module is the default `:sleep`, and it does nothing.
  """

  @doc """
  Prepares the agent `key` to sleep. The agent sleeps whatever this returns; an error is logged.
  """
  @callback prepare(WardrikCore.key(), opts :: term()) :: :ok | {:error, term()}

  @doc "Does nothing: the default `:sleep`."
  @spec prepare(WardrikCore.key(), term()) :: :ok
  def prepare(_key, _opts), do: :ok
end
