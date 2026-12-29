defmodule WardrikCore.Servers do
  @moduledoc """
  Starts durable servers, such as agents, chat rooms and workflow runs, and tries a start again
  when the cluster's registry still names a stopped process.

  `WardrikCore` uses it to start agents, which is what most apps need. [Running
  agents](running-agents.md) shows that.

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
  @move_timeout :timer.minutes(1)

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

  @doc """
  Starts `child` again on `:target_node`, stopping it where it runs. `opts` go to
  `DurableServer.Supervisor.rehome_child/3`.

  The move runs on the node where `child` runs, so it reads the state that node saved as the
  process stopped. A node that read it right away from elsewhere could find the state from before
  the stop. If `child` isn't running, the move runs on this node.

  Besides the failed starts above, the move is tried again when the registry still names a process
  that stopped: the target finds the key taken, or the old process stopped before it was asked to.
  It is also tried again when another node restarted the stopped process before the target could.
  If the node where `child` runs can't be reached, the move returns `{:error, {:badrpc, reason}}`.
  """
  @spec rehome_child(atom(), child(), keyword()) :: {:ok, {pid(), term()}} | {:error, term()}
  def rehome_child(supervisor, {_module, init_arg} = child, opts) do
    key = Keyword.fetch!(init_arg, :key)
    retry(child, &transient_move/1, fn -> rehome_where_running(supervisor, child, key, opts) end)
  end

  defp rehome_where_running(supervisor, child, key, opts) do
    supervisor
    |> DurableServer.Supervisor.lookup(key)
    |> host()
    |> :rpc.call(
      DurableServer.Supervisor,
      :rehome_child,
      [supervisor, child, opts],
      @move_timeout
    )
    |> take_reply()
  end

  defp host({pid, _meta}), do: node(pid)
  defp host(nil), do: node()

  defp take_reply({:badrpc, reason}), do: {:error, {:badrpc, reason}}
  defp take_reply(moved), do: moved

  defp start(child, fun), do: retry(child, &transient/1, fun)

  defp retry(child, transient, fun) do
    @starts
    |> WardrikCore.Retry.run(fun, transient: transient, announce: &announce(child, &1))
    |> take_answer()
  end

  defp transient({:error, {:shutdown, {:durable, {:fatal_exit, "invalid lock claim" <> _key}}}}),
    do: :registered

  defp transient({:error, :noproc}), do: :registered
  defp transient(_started), do: nil

  defp transient_move({:error, {:already_started, _holder}}), do: :registered
  defp transient_move({:error, {:shutdown_call_failed, _reason}}), do: :registered
  defp transient_move({:error, {:rehome_reservation_lost, _claim}}), do: :restarted
  defp transient_move(moved), do: transient(moved)

  defp announce({_module, opts}, retry) do
    Logger.warning(
      "Starting #{Keyword.fetch!(opts, :key)} again in #{retry.wait_ms} ms, try #{retry.attempt} of #{retry.attempts}: #{explain(retry.reason)}."
    )
  end

  defp explain(:registered), do: "the registry still names its last process"
  defp explain(:restarted), do: "another node restarted it first"

  defp take_answer({:ok, answer}), do: answer
  defp take_answer({:spent, answer, _tries}), do: answer
end
