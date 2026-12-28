defmodule Wardrik.EventLog.Subscribers do
  @moduledoc false

  @all "all"

  @doc "Returns the child spec of the group named `group`, which holds the subscriptions."
  @spec child_spec(atom()) :: Supervisor.child_spec()
  def child_spec(group), do: Wardrik.Membership.child_spec(group)

  @doc """
  Subscribes the calling process to `resources`. See `Wardrik.EventLog.resources()`.

  Returns once every other node in the cluster lists the subscription, so an event that any node
  publishes after this returns reaches the calling process. See `Wardrik.Membership.join/2`.
  """
  @spec subscribe(atom(), Wardrik.EventLog.resources() | :all) :: :ok
  def subscribe(group, resources) do
    joins =
      for {topic, covered} <- by_topic(resources),
          do: {topic, %{covers: Enum.uniq(hold(group, topic) ++ covered)}}

    Wardrik.Membership.join(group, joins)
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

  @doc "Sends `event` in a `{Wardrik.EventLog, log, event}` message to every process subscribed to `log`."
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
