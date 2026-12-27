defmodule WardrikCore.Servers do
  @moduledoc """
  Starts durable servers, such as agents, chat rooms and workflow runs, and tries a start again
  when the cluster's registry still names a stopped process.

  A process that stops leaves its key in the cluster's registry for a moment. A start in that
  moment fails, because the registry says another process holds the key, and that process is
  gone. The new process stops at once. If it stops before the start can watch it, the start
  can't read why, and fails with `{:error, :noproc}` instead. These functions try either start
  again up to three times, with up to 200 milliseconds between tries, and log a warning before
  each try. Every other result comes back unchanged.

      WardrikCore.Servers.ensure_started_child(MyApp.Rooms, {MyApp.Room, key: "C1", initial_state: %{}})
      #=> {:ok, {#PID<0.412.0>, %{}}}

  The functions take and return what `DurableServer.Supervisor.start_child/2` and
  `DurableServer.Supervisor.ensure_started_child/2` do.
  """

  require Logger

  @starts [attempts: 3, max_wait: 200]

  @typedoc "A durable server's module and its `:key` and `:initial_state`."
  @type child() :: {module(), keyword()}

  @doc """
  Starts `child` under `supervisor`. Fails if a process already holds its key. `opts` go to
  `DurableServer.Supervisor.start_child/3`, such as `:timeout`.
  """
  @spec start_child(atom(), child(), keyword()) :: {:ok, {pid(), term()}} | {:error, term()}
  def start_child(supervisor, child, opts \\ []),
    do: start(child, fn -> DurableServer.Supervisor.start_child(supervisor, child, opts) end)

  @doc "Returns the process that holds `child`'s key under `supervisor`, and starts it if none does."
  @spec ensure_started_child(atom(), child()) :: {:ok, {pid(), term()}} | {:error, term()}
  def ensure_started_child(supervisor, child),
    do: start(child, fn -> DurableServer.Supervisor.ensure_started_child(supervisor, child) end)

  defp start(child, fun) do
    @starts
    |> WardrikCore.Retry.run(fun, transient: &transient/1, announce: &announce(child, &1))
    |> take_answer()
  end

  defp transient({:error, {:shutdown, {:durable, {:fatal_exit, "invalid lock claim" <> _key}}}}),
    do: :registered

  defp transient({:error, :noproc}), do: :registered
  defp transient(_started), do: nil

  defp announce({_module, opts}, retry) do
    Logger.warning(
      "Starting #{Keyword.fetch!(opts, :key)} again in #{retry.wait_ms} ms, try #{retry.attempt} of #{retry.attempts}: the registry still names its last process."
    )
  end

  defp take_answer({:ok, answer}), do: answer
  defp take_answer({:spent, answer, _tries}), do: answer
end
