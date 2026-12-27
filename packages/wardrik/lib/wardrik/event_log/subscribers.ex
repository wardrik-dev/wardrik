defmodule Wardrik.EventLog.Subscribers do
  @moduledoc false

  @all "all"
  @settle 5_000

  @doc """
  Returns the child spec of the group named `group`, which holds the subscriptions.

  The group sends each subscription to the other nodes as soon as it's made, not in batches, so
  `subscribe/2` waits about one round trip between nodes.
  """
  @spec child_spec(atom()) :: Supervisor.child_spec()
  def child_spec(group) do
    Group.child_spec(
      name: group,
      log: false,
      replicated_sender_flush_interval: 0,
      replicated_pg_receiver_flush_interval: 0
    )
  end

  @doc """
  Subscribes the calling process to `resources`. See `Wardrik.EventLog.resources()`.

  Returns once every other node in the cluster lists the subscription, so an event that any node
  publishes after this returns reaches the calling process. A node that hasn't listed it within
  #{@settle} ms, as when the network between the nodes is down, lists it once it catches up.
  """
  @spec subscribe(atom(), Wardrik.EventLog.resources() | :all) :: :ok
  def subscribe(group, resources) do
    joins =
      for {topic, covered} <- by_topic(resources) do
        covers = Enum.uniq(hold(group, topic) ++ covered)
        :ok = Group.join(group, topic, %{covers: covers})
        {topic, covers}
      end

    group
    |> Group.nodes()
    |> :erpc.multicall(__MODULE__, :await_joins, [group, self(), joins, @settle], @settle + 1_000)

    :ok
  end

  @doc """
  Waits on this node until it lists each of `joins`, a `{topic, covers}` that `pid` joined, or
  until `timeout` ms pass. Another node calls it from `subscribe/2`.
  """
  @spec await_joins(atom(), pid(), [{String.t(), list()}], timeout()) :: :ok | :timeout
  def await_joins(group, pid, joins, timeout) do
    for {topic, _covers} <- joins, do: :ok = Group.monitor(group, topic)
    deadline = System.monotonic_time(:millisecond) + timeout

    joins
    |> Enum.reject(&listed?(group, pid, &1))
    |> await_listed(group, pid, deadline)
  end

  defp await_listed([], _group, _pid, _deadline), do: :ok

  defp await_listed(joins, group, pid, deadline) do
    wait = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:group, _events, _info} ->
        joins
        |> Enum.reject(&listed?(group, pid, &1))
        |> await_listed(group, pid, deadline)
    after
      wait -> :timeout
    end
  end

  defp listed?(group, pid, {topic, covers}) do
    group
    |> Group.members(topic)
    |> Enum.any?(fn {member, meta} -> member == pid and covers -- meta.covers == [] end)
  end

  @doc "Unsubscribes the calling process from `resources`."
  @spec unsubscribe(atom(), Wardrik.EventLog.resources() | :all) :: :ok
  def unsubscribe(group, resources) do
    for {topic, covered} <- by_topic(resources) do
      case hold(group, topic) -- covered do
        [] -> Group.leave(group, topic)
        held -> Group.join(group, topic, %{covers: held})
      end
    end

    :ok
  end

  @doc "Sends `event` to every process subscribed to `log`, as `{Wardrik.EventLog, log, event}`."
  @spec publish(atom(), Wardrik.EventLog.log(), map()) :: :ok
  def publish(group, {agent, _conversation} = log, event) do
    takers =
      for topic <- [topic(agent), @all],
          {pid, %{covers: covers}} <- Group.members(group, topic),
          Enum.any?(covers, &Wardrik.EventLog.covers?(&1, log)),
          uniq: true,
          do: pid

    Enum.each(takers, &send(&1, {Wardrik.EventLog, log, event}))
  end

  defp by_topic(:all), do: %{@all => [:all]}

  defp by_topic(resources),
    do: Enum.group_by(resources, &resource_topic/1)

  defp resource_topic({agent, _conversation}), do: topic(agent)
  defp resource_topic(agent), do: topic(agent)

  defp hold(group, topic) do
    Enum.concat(
      for {pid, %{covers: covers}} <- Group.local_members(group, topic),
          pid == self(),
          do: covers
    )
  end

  defp topic(agent), do: "agent:" <> URI.encode_www_form(agent)
end
