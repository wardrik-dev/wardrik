defmodule Wardrik.AgentTools do
  @moduledoc """
  Lets an agent work with other agents, and change its own schedule.

  For example, an agent that plans a trip asks a second agent to compare flights, and asks itself to check
  the prices again tomorrow. The `agents/*` tools act on other agents, and the `self/*` tools act on the
  agent itself. The agent can reach only the agents that its user can reach, because your
  `Wardrik.Authorizer` checks each call: see [Who may do what](access.md).

  List them in the agent's definition, as [Define agents](definitions.md) shows:

      tools: ["agents/*", "self/*"]

  | Tool | What it does |
  | --- | --- |
  | `agents_list` | Lists the agents it may read, with each one's name, description and status, and `"file": true` for one a file declares. |
  | `conversations_list` | Lists the conversations it may read by title, the one with the latest message first. |
  | `agent_read`, `self_read` | Reads an agent's status and what it waits on. |
  | `agent_definition_read`, `self_definition_read` | Reads a definition. |
  | `agent_ask` | Sends an agent a message. The answer comes back later as a message. |
  | `agent_define` | Defines or redefines a worker. |
  | `agent_schedule`, `self_schedule` | Asks an agent, or itself, something once at a time, or every so often. |
  | `agent_trigger_set`, `agent_trigger_remove`, `self_trigger_set`, `self_trigger_remove` | Changes triggers: schedules, feeds and webhooks. |

    * Each acts for the agent's resolved principal, with actor `{:agent, id}`. Your authorizer decides.
    * In a conversation private to one person, they also read that person's other private
      conversations. See `Wardrik.Operations.Privacy`.
    * An agent with no principal can use none of them.
    * Changes are gated: they ask a person unless the policy allows them by name.
    * `agent_ask` carries the asking run's labels.
    * A worker an agent defines is held to its definer's policy.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias Wardrik.Delegation
  alias Wardrik.Operations.Privacy
  alias Wardrik.Tool

  @agent [
    type: :string,
    required: true,
    doc: "The agent's ID from agents_list"
  ]
  @trigger [type: :string, required: true, doc: "The trigger's name"]
  @conversations 50
  @listed ~w(agent id title status waiting last_message_at)

  @impl Wardrik.Capability
  def tools(%Wardrik.Context{agent_id: id, principal: principal} = context, opts) do
    wardrik = Keyword.fetch!(opts, :wardrik)

    offer(Keyword.fetch!(opts, :reach), %{
      wardrik: wardrik,
      id: id,
      conversation: context.conversation,
      principal: principal,
      policy: nil,
      labels: []
    })
  end

  defp offer(:agents, me) do
    [
      read(
        "agents_list",
        "List the agents you may reach: each one's ID, display name, description and status. \"file\": true marks one an agent file declares, which only a person changes, by editing its file.",
        [],
        fn _args ->
          list(me)
        end
      ),
      read(
        "conversations_list",
        "List the conversations you may reach, the one with the latest message first: each one's agent, ID, title, status, how many calls wait in it, and when its last message came. Give agent to list one agent's conversations, and query to find the ones whose title contains it. It lists at most #{@conversations}.",
        [
          agent: [type: :string, doc: "The agent's ID from agents_list"],
          query: [type: :string, doc: "Text that the title contains"]
        ],
        &list_conversations(me, &1)
      ),
      read(
        "agent_read",
        "Read an agent's snapshot: its status, and what it waits on.",
        [agent: @agent],
        &run(me, "agent.read", %{"agent" => &1.agent})
      ),
      read(
        "agent_definition_read",
        "Read an agent's definition.",
        [agent: @agent],
        &run(me, "agent.definition", %{"agent" => &1.agent})
      ),
      change(
        "agent_ask",
        "Send an agent a message. This answers at once; the agent's answer comes back to you later as a message of its own.",
        [agent: @agent, content: [type: :string, required: true, doc: "What you ask it"]],
        &ask(me, &1.agent, &1.content, &2)
      ),
      change(
        "agent_define",
        "Define an agent as a worker, or define it again: its description, instructions, tools and triggers, in the fields a definition takes. It's held to your policy. An agent a file declares is refused: tell a person what to change in its file.",
        [
          agent: @agent,
          definition: [
            type: :map,
            required: true,
            doc: "The definition: model, instructions, tools, triggers and the rest"
          ]
        ],
        &define(me, &1.agent, &1.definition)
      ),
      change(
        "agent_schedule",
        "Schedule an agent a message: once at a time, or every so often. It answers with the schedule's name and its next run in next_at. agent_trigger_remove removes it.",
        schedule_schema(:agents),
        &schedule(me, &1["agent"], &1)
      ),
      change(
        "agent_trigger_set",
        "Set one of an agent's triggers by name: a schedule, a feed or a webhook. It answers with the next run, if any, in next_at.",
        trigger_schema(:agents),
        &set(me, &1["agent"], &1)
      ),
      change(
        "agent_trigger_remove",
        "Remove one of an agent's triggers.",
        [agent: @agent, trigger: @trigger],
        &run(me, "agent.trigger_remove", %{
          "agent" => &1.agent,
          "trigger" => &1.trigger
        })
      )
    ]
  end

  defp offer(:self, me) do
    self = me.id

    [
      read(
        "self_read",
        "Read your own snapshot: your status, and what you wait on.",
        [],
        fn _args -> run(me, "agent.read", own(me)) end
      ),
      read("self_definition_read", "Read your own definition.", [], fn _args ->
        run(me, "agent.definition", %{"agent" => self})
      end),
      change(
        "self_schedule",
        "Schedule yourself a message, to follow up or do something later: once at a time, or every so often. It answers with the schedule's name and its next run in next_at. self_trigger_remove removes it.",
        schedule_schema(:self),
        &schedule(me, self, &1)
      ),
      change(
        "self_trigger_set",
        "Set one of your own triggers by name: a schedule, a feed or a webhook. It answers with the next run, if any, in next_at.",
        trigger_schema(:self),
        &set_own(me, self, &1)
      ),
      change(
        "self_trigger_remove",
        "Remove one of your own triggers.",
        [trigger: @trigger],
        &run(me, "agent.trigger_remove", %{"agent" => self, "trigger" => &1.trigger})
      )
    ]
  end

  defp own(%{id: id, conversation: nil}), do: %{"agent" => id}

  defp own(%{id: id, conversation: conversation}),
    do: %{"agent" => id, "conversation" => conversation}

  # Both come from the operation's own input, so they keep to the protocol.
  defp trigger_schema(reach) do
    %{"properties" => properties, "required" => required} = trigger_input()
    properties = Map.drop(properties, ["name", "next_at", "ask_in"])
    reach(%{"type" => "object", "properties" => properties, "required" => required}, reach)
  end

  defp schedule_schema(reach) do
    %{"properties" => properties} = trigger_input()

    name =
      Map.put(
        properties["trigger"],
        "description",
        "A name for the schedule, to change or remove it later. One is made up if left out."
      )

    schema = %{
      "type" => "object",
      "description" => "One of at or every.",
      "properties" =>
        properties
        |> Map.take(["agent", "at", "every", "timezone", "prompt"])
        |> Map.put("name", name),
      "required" => ["agent", "prompt"]
    }

    reach(schema, reach)
  end

  defp trigger_input, do: WardrikProtocol.operation("agent.trigger_set").input

  defp reach(schema, :agents),
    do: put_in(schema, ["properties", "agent", "description"], @agent[:doc])

  defp reach(schema, :self) do
    schema
    |> Map.update!("properties", &Map.delete(&1, "agent"))
    |> Map.update!("required", &List.delete(&1, "agent"))
  end

  defp read(name, description, schema, run),
    do: tool(name, description, schema, run, read_only: true, idempotent: true)

  defp change(name, description, schema, run),
    do: tool(name, description, schema, run, gated: true)

  defp tool(name, description, schema, run, annotations) do
    Tool.new!(
      name: name,
      description: description,
      schema: schema,
      run: fn args, context -> call(run, args, context) end,
      annotations: annotations
    )
  end

  defp call(run, args, _context) when is_function(run, 1), do: run.(args)
  defp call(run, args, context), do: run.(args, context)

  # Each agent's description says what it is, since its ID may not.
  defp list(me) do
    with {:ok, %{"agents" => agents}} <- run(me, "agents.list", %{}) do
      wardrik = Wardrik.Instance.fetch!(me.wardrik)

      {:ok,
       %{
         "agents" =>
           for(
             agent <- agents,
             do:
               declare(wardrik, Map.take(agent, ["id", "display_name", "status", "description"]))
           )
       }}
    end
  end

  defp declare(wardrik, %{"id" => id} = agent) do
    if Wardrik.Declarations.declared?(wardrik, id),
      do: Map.put(agent, "file", true),
      else: agent
  end

  defp ask(me, agent, message, context) do
    random = :crypto.strong_rand_bytes(12)
    id = "msg_" <> Base.url_encode64(random, padding: false)
    me = %{me | labels: Context.labels(context)}

    asker = {me.id, me.conversation}

    with :ok <- Delegation.record_ask(me.wardrik, asker: asker, agent: agent, message: id) do
      me
      |> run("agent.ask", %{"agent" => agent, "content" => message, "id" => id})
      |> forget_unsent(me.wardrik, agent, id)
    end
  end

  defp forget_unsent({:ok, _output} = sent, _wardrik, _agent, _id), do: sent

  defp forget_unsent({:error, _why} = unsent, wardrik, agent, id) do
    :ok = Delegation.delete_ask(wardrik, agent: agent, message: id)
    unsent
  end

  defp define(me, agent, definition) do
    wardrik = Wardrik.Instance.fetch!(me.wardrik)

    input =
      definition
      |> Wardrik.Type.json()
      |> Map.put("agent", agent)

    run(%{me | policy: policy(wardrik, me.id)}, "agent.define", input)
  end

  defp policy(wardrik, id) do
    case Wardrik.Definitions.fetch(wardrik, id) do
      {:ok, %{"policy" => policy}} -> policy
      _unbounded -> nil
    end
  end

  defp set(me, agent, args), do: run(me, "agent.trigger_set", Map.put(args, "agent", agent))

  # A trigger an agent sets itself from a conversation answers in that conversation, so a
  # follow-up asked for in a thread comes back in the thread.
  defp set_own(%{conversation: nil} = me, agent, args), do: set(me, agent, args)
  defp set_own(me, agent, %{"history" => "clear"} = args), do: set(me, agent, args)

  defp set_own(%{conversation: conversation} = me, agent, args),
    do: set(me, agent, Map.put(args, "ask_in", conversation))

  defp schedule(me, agent, args) do
    {name, fields} = Map.pop_lazy(args, "name", &schedule_name/0)
    set_own(me, agent, Map.put(fields, "trigger", name))
  end

  defp schedule_name do
    random = :crypto.strong_rand_bytes(4)
    "schedule-" <> Base.encode32(random, case: :lower, padding: false)
  end

  defp run(%{principal: nil, id: id}, _operation, _input),
    do: {:error, "#{id} acts for no one, so it can't reach other agents."}

  defp run(me, operation, input) do
    result =
      me
      |> scope()
      |> Wardrik.run(operation, input)

    case result do
      {:ok, nil} -> {:ok, %{"ok" => true}}
      {:ok, output} -> {:ok, output}
      {:error, error} -> {:error, error.message}
    end
  end

  defp list_conversations(me, args) do
    input =
      args
      |> Map.take([:agent, :query])
      |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
      |> Map.put("limit", @conversations)

    with {:ok, %{"conversations" => conversations}} <- run(me, "conversations.list", input) do
      {:ok, %{"conversations" => Enum.map(conversations, &Map.take(&1, @listed))}}
    end
  end

  defp scope(
         %{wardrik: wardrik, id: id, principal: principal, policy: policy, labels: labels} = me
       ) do
    context =
      wardrik
      |> Wardrik.Instance.fetch!()
      |> Privacy.agent_context({id, me.conversation})

    scope = Wardrik.as(wardrik, principal, actor: {:agent, id}, context: context)
    %{scope | policy: policy, labels: labels}
  end
end
