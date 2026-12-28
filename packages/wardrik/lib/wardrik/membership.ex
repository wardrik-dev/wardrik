defmodule Wardrik.Membership do
  @moduledoc false

  @settle 5_000

  @doc """
  Returns the child spec of the group named `group`.

  The group sends each join to the other nodes as soon as it's made, not in batches, so `join/2`
  waits about one round trip between nodes.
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
  Joins the calling process to each `{key, meta}` of `joins` in `group`.

  Returns once every other node in the cluster lists each join, so a message that any node sends
  to the key's members after this returns reaches the calling process. A node that hasn't listed a
  join within #{@settle} ms, for example when the network between the nodes is down, lists it once
  it catches up. A node that joins the cluster after this returns gets the joins with the rest of
  the group, when it connects.
  """
  @spec join(atom(), [{String.t(), map()}]) :: :ok
  def join(group, joins) do
    for {key, meta} <- joins, do: :ok = Group.join(group, key, meta)

    group
    |> Group.nodes()
    |> :erpc.multicall(__MODULE__, :await_joins, [group, self(), joins, @settle], @settle + 1_000)

    :ok
  end

  @doc """
  Waits on this node until it lists each of `joins`, a `{key, meta}` that `pid` joined, or until
  `timeout` ms pass. Another node calls it from `join/2`.
  """
  @spec await_joins(atom(), pid(), [{String.t(), map()}], timeout()) :: :ok | :timeout
  def await_joins(group, pid, joins, timeout) do
    for {key, _meta} <- joins, do: :ok = Group.monitor(group, key)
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

  defp listed?(group, pid, {key, meta}) do
    group
    |> Group.members(key)
    |> Enum.member?({pid, meta})
  end
end
