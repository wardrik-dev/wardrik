defmodule Wardrik.Operations.Privacy do
  @moduledoc """
  Keeps a person's conversations private to them. Each operation on one conversation passes
  through `check/3`, and each list of conversations, calls or events passes through the
  functions here, so no surface needs a rule of its own.

  [Talk to agents](talking.md) introduces conversations, and [Who may do what](access.md) covers
  who may read an agent.

  `Wardrik.Operations.Conversations.Access.choose/1` says which conversations are private. An
  agent's main conversation is always shared. So is a conversation that has no record yet:
  `agent.ask` writes the record of a conversation it starts before the message reaches the agent,
  so only a trigger or another agent starts a conversation that has no record.

  Only the participants of a private conversation read it: its title, messages, timeline, events
  and calls. Only they send it messages, clear it, replay its policy decisions or sign in for its
  calls. An agent reads it too while it works in another conversation private to the same one
  person, because what it reads there goes back to that person alone. `agent_context/2` gives its
  tools' scope that person as `:acts_for`. In a shared conversation, or one with several
  participants, an agent reads only shared conversations, so nothing private reaches others. This
  also holds for an agent that belongs to the participant.

  Anyone else whom the authorizer lets read the agent sees what surrounds the conversation: that
  it exists, who started it, its status, its runs and their cost. They may cancel, stop and move
  it if the authorizer allows. Whoever the authorizer lets decide the agent's calls sees each
  call in it that waits on a person, without the rest of the conversation, and decides it.

  Your app starts a conversation for a person, such as a report for them, with a scope whose
  context has `:acts_for`:

      wardrik
      |> Wardrik.as("reports", context: %{acts_for: "user_42"})
      |> Wardrik.Agent.ask("agt_1", "Write this week's report.", conversation: "report-2026-51")

  The conversation is private to `user_42`, and that scope also reads and writes it. Only your
  code sets a scope's context, so no request over HTTP or MCP, and no agent, starts one for
  someone else. Its tools act for the scope's principal, not for the person, so they reach only
  what that principal may reach.

  The authorizer gets the participants in the request's context under `:participants`, so a host
  can narrow who acts on a conversation further.
  """

  alias Wardrik.Authorizer
  alias Wardrik.Error
  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Conversations.Access
  alias Wardrik.Operations.Running
  alias Wardrik.Scope

  @content [
    "agent.ask",
    "agent.clear",
    "agent.events",
    "agent.timeline",
    "agent.policy_replay",
    "agent.calls",
    "agent.authorization"
  ]

  @doc "Returns who reads the conversation `key`."
  @spec fetch(Wardrik.t(), Running.key()) :: Access.t()
  def fetch(_wardrik, {_agent, nil}), do: :shared

  def fetch(wardrik, key) do
    case Conversations.fetch_saved(wardrik, key) do
      nil -> :shared
      record -> record.access
    end
  end

  @doc "Returns whether `scope` reads the conversation `key`."
  @spec reads?(Scope.t(), Running.key()) :: boolean()
  def reads?(%Scope{wardrik: wardrik} = scope, key) do
    access = fetch(wardrik, key)
    Access.reads?(scope, access)
  end

  @doc """
  Returns the scope context of an agent's tools in the conversation `key`: `%{acts_for: id}` when
  the conversation is private to the one person `id`, and `%{}` otherwise.
  """
  @spec agent_context(Wardrik.t(), Running.key()) :: map()
  def agent_context(wardrik, key) do
    case fetch(wardrik, key) do
      {:private, [id]} -> %{acts_for: id}
      _access -> %{}
    end
  end

  @doc "Returns the authorizer's context for the conversation `key`, with its participants."
  @spec context(Wardrik.t(), Running.key()) :: map()
  def context(wardrik, {_agent, conversation} = key) do
    case fetch(wardrik, key) do
      :shared -> %{conversation: conversation}
      {:private, ids} -> %{conversation: conversation, participants: ids}
    end
  end

  @doc """
  Returns `:ok` when `scope` may run the operation `id` on the conversation `key`. Only the
  participants of a private conversation run the operations that read or change what's in it.
  """
  @spec check(Scope.t(), String.t(), Running.key()) :: :ok | {:error, Error.t()}
  def check(scope, id, key) when id in @content, do: refuse(reads?(scope, key), key)
  def check(_scope, _id, _key), do: :ok

  defp refuse(true, _key), do: :ok

  defp refuse(false, key),
    do:
      {:error, Error.new(:forbidden, "#{Running.describe(key)} is private to the people in it.")}

  @doc """
  Returns the snapshot of the conversation `key` without the calls it waits on, when `scope`
  doesn't read the conversation. `interrupts.list` shows those calls to whoever may decide them.
  """
  @spec hide_calls(map(), Scope.t(), Running.key()) :: map()
  def hide_calls(snapshot, scope, key) do
    case reads?(scope, key) do
      true -> snapshot
      false -> drop_calls(snapshot)
    end
  end

  defp drop_calls(snapshot) do
    snapshot
    |> Map.update!("activity", &drop_waiting/1)
    |> Map.put("interrupts", [])
  end

  defp drop_waiting(%{"doing" => doing} = activity),
    do: %{activity | "doing" => Enum.map(doing, &Map.delete(&1, "interrupts"))}

  @doc """
  Returns what `scope` may see of `listed`, a conversation from `conversations.list`. A
  private conversation names its participants, and loses its title for anyone else.
  """
  @spec describe(map(), Scope.t(), Access.t()) :: map()
  def describe(listed, _scope, :shared), do: listed

  def describe(listed, scope, {:private, ids} = access) do
    listed = Map.put(listed, "participants", ids)

    case Access.reads?(scope, access) do
      true -> listed
      false -> Map.delete(listed, "title")
    end
  end

  @doc """
  Returns whether `scope` sees the calls that wait on a person in the conversation `key`: when it
  reads the conversation, or when the authorizer lets it decide the agent's calls.
  """
  @spec sees_calls?(Scope.t(), Running.key()) :: boolean()
  def sees_calls?(scope, {agent, _conversation} = key) do
    reads?(scope, key) or
      Authorizer.authorize(scope,
        action: "agent.decide",
        resource: {:agent, agent},
        context: context(scope.wardrik, key)
      ) == :ok
  end

  @doc "Returns the events of `events` that `scope` reads."
  @spec filter_events([map()], Scope.t()) :: [map()]
  def filter_events(events, scope) do
    events
    |> filter_stream(scope, & &1)
    |> Enum.to_list()
  end

  @doc """
  Returns the items of the stream `items` whose event `scope` reads. `to_event` returns an item's
  event. Each conversation's record is read once.
  """
  @spec filter_stream(Enumerable.t(), Scope.t(), (term() -> map())) :: Enumerable.t()
  def filter_stream(items, scope, to_event) do
    Stream.transform(items, %{}, fn item, known ->
      event = to_event.(item)
      key = {event["agent"], event["conversation"]}
      {reads?, known} = remember(known, scope, key)
      keep(item, reads?, known)
    end)
  end

  defp remember(known, scope, key) do
    case Map.fetch(known, key) do
      {:ok, reads?} ->
        {reads?, known}

      :error ->
        reads? = reads?(scope, key)
        {reads?, Map.put(known, key, reads?)}
    end
  end

  defp keep(item, true, known), do: {[item], known}
  defp keep(_item, false, known), do: {[], known}
end
