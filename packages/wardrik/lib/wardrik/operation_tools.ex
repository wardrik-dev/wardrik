defmodule Wardrik.OperationTools do
  @moduledoc """
  Lets an agent look into and run the deployment itself, such as an assistant that finds out why another
  agent failed.

  Each tool is one of Wardrik's operations, such as `agent.runs` or `agent.stop`: the same actions that
  your app calls as functions. [Operations](operations.md) introduces them. Your `Wardrik.Authorizer` checks
  each call for the agent's user.

  List them in the agent's definition, as [Define agents](definitions.md) shows:

      tools: ["agents/*", "ops/read", "ops/agent.stop", "ops/deployment.reload"]

    * `ops/read` gives every operation that only reads, such as `agent_runs`, `agent_timeline`,
      `agent_resolved`, `audit_list`, `interrupts_list` and `deployment_runtime`. It leaves out the
      reads `agents/*` gives (`agents_list`, `conversations_list`, `agent_read` and the
      definition), and the raw event logs, `agent.events` and `events.list`.
    * `ops/ID` gives one operation, such as `ops/agent.runs` or `ops/agent.stop`.

  Each tool is named after its operation, with `_` for `.`: `agent.runs` is `agent_runs`. Its
  arguments are the operation's input. The tools are the group `ops`. If their definitions are larger
  than 4 KB together, the agent opens the ones it needs. See `Wardrik.ToolGroups`.

    * Each acts for the agent's resolved principal, with actor `{:agent, id}`. Your authorizer
      decides each call. An agent with no principal can use none of them.
    * In a conversation private to one person, they also read that person's other private
      conversations. See `Wardrik.Operations.Privacy`.
    * Changes are gated: they ask a person unless the policy allows them by name.
    * Approving, denying and deciding calls are never tools. A person decides them.
    * A file written with `ops/knowledge.put` keeps the labels of what the agent has read.
    * Nor are the `agent.file*` operations. Agents reach files through workspace mounts.
    * Defining agents, their triggers and messages to them are `agents/*` tools. See
      `Wardrik.AgentTools`.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias Wardrik.Operations.Privacy
  alias Wardrik.Tool

  @group Tool.Group.new("ops",
           summary:
             "Look into and run this deployment: runs, waiting calls, policies, workflows, knowledge and resource use."
         )

  # Operations agents/* gives, with its own rules.
  @agent_tools ~w(agents.list conversations.list agent.read agent.definition agent.define
                  agent.trigger_set agent.trigger_remove agent.ask)

  # A person decides calls, and outside callers deliver hooks and chat messages. Agents reach
  # files through workspace mounts, which keep the labels these operations leave behind.
  @never ~w(agent.decide agent.approve agent.deny hook.broker hook.deliver hook.deliver_with_secret
            channel.deliver agent.files agent.file agent.file_put agent.file_delete)

  @logs ~w(agent.events events.list)

  @doc "Returns whether `id` names an operation an agent may be given as `ops/ID`."
  @spec offered?(String.t()) :: boolean()
  def offered?(id) do
    case WardrikProtocol.operation(id) do
      %{} -> id not in @agent_tools and id not in @never and id not in @logs
      nil -> false
    end
  end

  @impl Wardrik.Capability
  def tools(%Context{agent_id: id, principal: principal, conversation: conversation}, opts) do
    me = %{
      wardrik: Keyword.fetch!(opts, :wardrik),
      id: id,
      conversation: conversation,
      principal: principal
    }

    opts
    |> Keyword.fetch!(:operations)
    |> operations()
    |> Enum.map(&tool(me, &1))
  end

  defp operations(:read),
    do:
      for(
        %{effect: "read", id: id} = operation <- WardrikProtocol.operations(),
        offered?(id),
        do: operation
      )

  defp operations(id), do: [WardrikProtocol.operation(id)]

  defp tool(me, operation) do
    Tool.new!(
      name: String.replace(operation.id, ".", "_"),
      description: Wardrik.HTTP.MCP.Tool.build_description(operation),
      schema: operation.input,
      group: @group,
      run: fn args, context ->
        run(Map.put(me, :labels, Context.labels(context)), operation.id, args)
      end,
      annotations: annotations(operation.effect)
    )
  end

  defp annotations("read"), do: [read_only: true, idempotent: true]
  defp annotations("destructive"), do: [gated: true, destructive: true]
  defp annotations("change"), do: [gated: true]

  defp run(%{principal: nil, id: id}, _operation, _input),
    do: {:error, "#{id} acts for no one, so it can't run operations."}

  defp run(me, operation, input) do
    context =
      me.wardrik
      |> Wardrik.Instance.fetch!()
      |> Privacy.agent_context({me.id, me.conversation})

    scope = Wardrik.as(me.wardrik, me.principal, actor: {:agent, me.id}, context: context)

    case Wardrik.run(%{scope | labels: me.labels}, operation, input) do
      {:ok, nil} -> {:ok, %{"ok" => true}}
      {:ok, output} -> {:ok, output}
      {:error, error} -> {:error, error.message}
    end
  end
end
