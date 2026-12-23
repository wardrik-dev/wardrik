defmodule Wardrik.Workflows.ConcurrencyGroup do
  @moduledoc false

  use DurableServer, vsn: 1

  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run

  @doc "Returns the key of the server of `owner`'s group `group`."
  @spec key(String.t(), String.t()) :: String.t()
  def key(owner, group) do
    digest =
      :sha256
      |> :crypto.hash(owner <> "\n" <> group)
      |> binary_part(0, 15)
      |> Base.url_encode64(padding: false)

    "group-" <> digest
  end

  @impl DurableServer
  def dump_state(%{owner: owner, group: group}), do: %{"owner" => owner, "group" => group}

  @impl DurableServer
  def load_state(_vsn, %{"owner" => owner, "group" => group}), do: %{owner: owner, group: group}

  @impl DurableServer
  def init(%{owner: owner, group: group}, %{wardrik: wardrik}) do
    send(self(), :settle)
    {:ok, %{wardrik: wardrik, owner: owner, group: group}, permanent: true}
  end

  @impl DurableServer
  def handle_call({:admit, id}, _from, state) do
    case Records.get(state.wardrik, id) do
      %Run{status: :pending} = run -> admit(state, run)
      _ended -> :ok
    end

    {:reply, :ok, state}
  end

  @impl DurableServer
  def handle_cast(:settle, state), do: settle(state)

  @impl DurableServer
  def handle_info(:settle, state), do: settle(state)

  defp admit(state, %Run{workflow: %{concurrency: %{cancel_in_progress: true}}} = run) do
    state
    |> list_members()
    |> Enum.reject(&(&1.id == run.id))
    |> Enum.each(&Engine.cancel(state.wardrik, &1.id))

    start(state, run)
  end

  defp admit(state, run) do
    {running, pending} = split_members(state)
    others = Enum.reject(pending, &(&1.id == run.id))
    keep_newest(state, [run | others], running)
  end

  defp settle(state) do
    {running, pending} = split_members(state)
    newest_first = Enum.sort_by(pending, & &1.started_at, {:desc, DateTime})

    case keep_newest(state, newest_first, running) do
      :ok -> {:noreply, state}
      :empty -> {:stop, :delete, state}
    end
  end

  defp split_members(state) do
    state
    |> list_members()
    |> Enum.split_with(&(&1.status == :running))
  end

  defp keep_newest(_state, [], []), do: :empty
  defp keep_newest(_state, [], _running), do: :ok

  defp keep_newest(state, [newest | older], running) do
    Enum.each(older, &Engine.cancel(state.wardrik, &1.id))
    if running == [], do: start(state, newest), else: :ok
  end

  defp start(state, run) do
    :ok = Records.put(state.wardrik, %{run | status: :running})
    Engine.carry_on(state.wardrik, run.id)
  end

  defp list_members(state) do
    state.wardrik
    |> Records.running()
    |> Enum.map(&Records.get(state.wardrik, &1))
    |> Enum.filter(&(&1 && &1.owner == state.owner && &1.group == state.group))
  end
end
