defmodule Wardrik.Workers.Index do
  @moduledoc """
  This node's index of the tools that connected workers offer, built from the workers' group.

  `Wardrik.Workers` introduces workers and the tools that they offer.

  The workers' group holds each connection with its scope and its tools, on every node. An agent
  reads offers here instead, so that the time to load an agent's tools and to route a call
  depends on how many tools and scopes there are, not on how many connections there are.

    * Connections with the same scope share one subject, so the authorizer decides once for all
      of them.
    * For each subject and tool, the index keeps how many connections offer it, the time the first
      of them connected, and each different way they describe it.
    * A random connection of a subject that offers a tool takes one read.

  The index follows the group's `:joined` and `:left` events, so it lags the group by the events
  waiting in its mailbox. `await/2` returns once it lists an offer that this node made.

  It is a child after the workers' group under `:rest_for_one`, so it restarts and reads the whole
  group again when the group restarts. Its table goes with it, so the offers read during a restart
  are none.
  """

  use GenServer

  alias Wardrik.Scope

  @group "workers"
  @tries 3
  @draws 64

  defmodule Entry do
    @moduledoc """
    What one subject offers of one tool. A subject is the user that a worker connected for.
    `Wardrik.Workers` introduces workers.

      * `:subject` - the subject's number on this node.
      * `:principal` - the subject's principal's ID.
      * `:name` - the tool's name.
      * `:since` - when the first connection of the subject that offers it connected.
      * `:connections` - how many connections of the subject offer it.
      * `:tools` - each different description of the tool that they give, the first
        connection's first.
    """

    @enforce_keys [:subject, :principal, :name, :since, :connections, :tools]
    defstruct @enforce_keys

    @type t() :: %__MODULE__{
            subject: pos_integer(),
            principal: String.t(),
            name: String.t(),
            since: integer(),
            connections: pos_integer(),
            tools: [map(), ...]
          }
  end

  @doc false
  @spec child_spec(Wardrik.t()) :: Supervisor.child_spec()
  def child_spec(wardrik),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [wardrik.name]}}

  @doc "Starts the index of `instance`'s workers."
  @spec start_link(atom()) :: GenServer.on_start()
  def start_link(instance), do: GenServer.start_link(__MODULE__, instance, name: name(instance))

  @doc """
  Returns once the index lists the calling process's offer `meta`. `Wardrik.Workers.offer/3`
  joined the workers' group with that offer.
  """
  @spec await(atom(), map()) :: :ok
  def await(instance, meta) do
    instance
    |> name()
    |> GenServer.call({:await, self(), meta})
  end

  @doc "Returns each subject's number and scope."
  @spec subjects(atom()) :: [{pos_integer(), Scope.t()}]
  def subjects(instance) do
    instance
    |> name()
    |> :ets.select([{{{:subject, :"$1"}, :"$2"}, [], [{{:"$1", :"$2"}}]}])
  end

  @doc "Returns what `subjects` offer, one entry for each subject and tool."
  @spec entries(atom(), [{pos_integer(), Scope.t()}]) :: [Entry.t()]
  def entries(instance, subjects) do
    table = name(instance)

    for {subject, scope} <- subjects,
        {name, connections} <- read_sizes(table, subject),
        entry <- read_entry(table, subject, scope, name, connections),
        do: entry
  end

  @doc "Returns what `subjects` offer of the tool `name`."
  @spec entries(atom(), [{pos_integer(), Scope.t()}], String.t()) :: [Entry.t()]
  def entries(instance, subjects, name) do
    table = name(instance)

    for {subject, scope} <- subjects,
        {_key, connections} <- :ets.lookup(table, {:size, subject, name}),
        entry <- read_entry(table, subject, scope, name, connections),
        do: entry
  end

  @doc """
  Returns the pid and the tool of one connection, at random, of those that `entries` count and
  that aren't in `tried`. Each of those connections is as likely as any other.

  Returns `nil` if none of them is connected now.
  """
  @spec pick(atom(), [Entry.t()], [pid()]) :: {pid(), map()} | nil
  def pick(instance, entries, tried) do
    total = Enum.sum_by(entries, & &1.connections)
    table = name(instance)

    fn -> pick_slot(table, entries, :rand.uniform(total) - 1, @tries) end
    |> Stream.repeatedly()
    |> Stream.take(draws(total - length(tried)))
    |> Enum.find(&untried?(&1, tried))
  end

  defp draws(left) when left > 0, do: @draws
  defp draws(_left), do: 0

  defp untried?({pid, _tool}, tried), do: pid not in tried
  defp untried?(nil, _tried), do: true

  defp pick_slot(_table, _entries, _draw, 0), do: nil

  defp pick_slot(table, [%Entry{connections: connections} | rest], draw, tries)
       when draw >= connections,
       do: pick_slot(table, rest, draw - connections, tries)

  defp pick_slot(table, [%Entry{subject: subject, name: name} = entry | _rest], _draw, tries) do
    case read_size(table, subject, name) do
      0 -> nil
      connections -> read_slot(table, entry, :rand.uniform(connections) - 1, tries)
    end
  end

  defp pick_slot(_table, [], _draw, _tries), do: nil

  defp read_slot(table, %Entry{subject: subject, name: name} = entry, slot, tries) do
    case :ets.lookup(table, {:slot, subject, name, slot}) do
      [{_key, pid, tool}] -> {pid, tool}
      [] -> pick_slot(table, [entry], 0, tries - 1)
    end
  end

  defp read_size(table, subject, name) do
    case :ets.lookup(table, {:size, subject, name}) do
      [{_key, connections}] -> connections
      [] -> 0
    end
  end

  defp read_sizes(table, subject),
    do: :ets.select(table, [{{{:size, subject, :"$1"}, :"$2"}, [], [{{:"$1", :"$2"}}]}])

  defp read_entry(table, subject, scope, name, connections) do
    first = [{{{:since, subject, name, :"$1", :_}, :"$2"}, [], [{{:"$1", :"$2"}}]}]

    case :ets.select(table, first, 1) do
      {[earliest], _more} -> [build_entry(table, subject, scope, name, connections, earliest)]
      :"$end_of_table" -> []
    end
  end

  defp build_entry(table, subject, scope, name, connections, {since, first}) do
    others = :ets.select(table, [{{{:tool, subject, name, :"$1"}, :_}, [], [:"$1"]}])

    %Entry{
      subject: subject,
      principal: scope.principal.id,
      name: name,
      since: since,
      connections: connections,
      tools: [first | List.delete(others, first)]
    }
  end

  @impl GenServer
  def init(instance) do
    group = Wardrik.Workers.group(instance)
    :ok = Group.monitor(group, @group)

    table =
      instance
      |> name()
      |> :ets.new([:ordered_set, :protected, :named_table, read_concurrency: true])

    state = %{table: table, subjects: %{}, members: %{}, next: 1, waiting: %{}}

    state =
      group
      |> Group.members(@group)
      |> Enum.reduce(state, fn {pid, meta}, state -> join(state, pid, meta) end)

    {:ok, state}
  end

  @impl GenServer
  def handle_call({:await, pid, meta}, from, state) do
    case state.members do
      %{^pid => %{meta: ^meta}} -> {:reply, :ok, state}
      _members -> {:noreply, %{state | waiting: Map.put(state.waiting, pid, {from, meta})}}
    end
  end

  @impl GenServer
  def handle_info({:group, events, _info}, state),
    do: {:noreply, Enum.reduce(events, state, &apply_event/2)}

  defp apply_event(%Group.Event{type: :joined, key: @group, pid: pid, meta: meta}, state) do
    state
    |> join(pid, meta)
    |> answer_waiting(pid, meta)
  end

  defp apply_event(%Group.Event{type: :left, key: @group, pid: pid}, state) do
    state
    |> leave(pid)
    |> Map.update!(:waiting, &Map.delete(&1, pid))
  end

  defp apply_event(_event, state), do: state

  defp answer_waiting(state, pid, meta) do
    case Map.pop(state.waiting, pid) do
      {{from, ^meta}, waiting} ->
        GenServer.reply(from, :ok)
        %{state | waiting: waiting}

      {_other, _waiting} ->
        state
    end
  end

  defp join(state, pid, meta) do
    case state.members do
      %{^pid => %{meta: ^meta}} -> state
      _members -> add(leave(state, pid), pid, meta)
    end
  end

  defp add(state, pid, %{scope: scope, tools: tools, since: since} = meta) do
    {subject, state} = enter(state, scope)

    slots =
      tools
      |> Enum.uniq_by(& &1["name"])
      |> Map.new(fn tool -> {tool["name"], add_tool(state.table, subject, pid, since, tool)} end)

    member = %{meta: meta, subject: subject, slots: slots}
    %{state | members: Map.put(state.members, pid, member)}
  end

  defp add_tool(table, subject, pid, since, %{"name" => name} = tool) do
    :ets.insert(table, {{:since, subject, name, since, pid}, tool})
    :ets.update_counter(table, {:tool, subject, name, tool}, 1, {{:tool, subject, name, tool}, 0})
    slot = :ets.update_counter(table, {:size, subject, name}, 1, {{:size, subject, name}, 0}) - 1
    :ets.insert(table, {{:slot, subject, name, slot}, pid, tool})
    {tool, slot}
  end

  defp enter(state, scope) do
    case state.subjects do
      %{^scope => {subject, connections}} ->
        {subject, put_in(state.subjects[scope], {subject, connections + 1})}

      _subjects ->
        :ets.insert(state.table, {{:subject, state.next}, scope})
        subjects = Map.put(state.subjects, scope, {state.next, 1})
        {state.next, %{state | subjects: subjects, next: state.next + 1}}
    end
  end

  defp leave(state, pid) do
    case Map.pop(state.members, pid) do
      {nil, _members} -> state
      {member, members} -> remove(%{state | members: members}, pid, member)
    end
  end

  defp remove(state, pid, %{meta: %{scope: scope, since: since}, subject: subject, slots: slots}) do
    state =
      Enum.reduce(slots, state, fn {name, {tool, slot}}, state ->
        remove_tool(state, subject, pid, since, name, tool, slot)
      end)

    exit_subject(state, scope)
  end

  defp remove_tool(state, subject, pid, since, name, tool, slot) do
    table = state.table
    :ets.delete(table, {:since, subject, name, since, pid})
    count_down(table, {:tool, subject, name, tool})
    last = count_down(table, {:size, subject, name})
    move_last(state, subject, name, slot, last)
  end

  defp move_last(state, subject, name, slot, slot) do
    :ets.delete(state.table, {:slot, subject, name, slot})
    state
  end

  defp move_last(state, subject, name, slot, last) do
    [{_key, moved, tool}] = :ets.lookup(state.table, {:slot, subject, name, last})
    :ets.insert(state.table, {{:slot, subject, name, slot}, moved, tool})
    :ets.delete(state.table, {:slot, subject, name, last})
    put_in(state.members[moved].slots[name], {tool, slot})
  end

  defp count_down(table, key) do
    case :ets.update_counter(table, key, {2, -1}) do
      0 ->
        :ets.delete(table, key)
        0

      left ->
        left
    end
  end

  defp exit_subject(state, scope) do
    case state.subjects do
      %{^scope => {subject, 1}} ->
        :ets.delete(state.table, {:subject, subject})
        %{state | subjects: Map.delete(state.subjects, scope)}

      %{^scope => {subject, connections}} ->
        put_in(state.subjects[scope], {subject, connections - 1})
    end
  end

  defp name(instance) do
    instance
    |> Wardrik.Workers.group()
    |> Module.concat(Index)
  end
end
