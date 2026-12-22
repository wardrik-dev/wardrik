defmodule WardrikWeb.RunFeed do
  @moduledoc """
  Sends a LiveView each change of one workflow run, from the stream of `workflow_runs.get`.

    * The LiveView receives `{WardrikWeb.RunFeed, run}` with the whole run each time the run
      changes, first with the run as it is.
    * If the stream closes or the server is unavailable, the LiveView receives
      `{WardrikWeb.RunFeed, {:lost, id}}`. It can start the feed again.
    * The feed runs in a process linked to the LiveView. `stop/1` ends it.
  """

  @doc "Starts following the run `id` of `owner`, in `scope`, for the calling LiveView."
  @spec start(Wardrik.Scope.t(), String.t(), String.t()) :: pid()
  def start(scope, owner, id) do
    lv = self()
    # It is linked to the page, and ends with it.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    {:ok, feed} = Task.start_link(fn -> follow(lv, scope, %{"owner" => owner, "run" => id}) end)
    feed
  end

  @doc "Stops a feed that `start/3` started. `nil` is no feed."
  @spec stop(pid() | nil) :: :ok
  def stop(nil), do: :ok

  def stop(feed) do
    Process.unlink(feed)
    Process.exit(feed, :kill)
    :ok
  end

  defp follow(lv, scope, %{"run" => id} = input) do
    with {:ok, stream} <- Wardrik.Scope.stream(scope, "workflow_runs.get", input) do
      Enum.each(stream, fn {run, _cursor} -> send(lv, {__MODULE__, run}) end)
    end

    send(lv, {__MODULE__, {:lost, id}})
  end
end
