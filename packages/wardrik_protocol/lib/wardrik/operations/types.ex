defmodule Wardrik.Operations.Types do
  @moduledoc false

  alias Wardrik.Agent
  alias Wardrik.AgentFile
  alias Wardrik.AgentResolved
  alias Wardrik.AgentRuntime
  alias Wardrik.Authorization
  alias Wardrik.Call
  alias Wardrik.ChannelResponse
  alias Wardrik.Connecting
  alias Wardrik.Connection
  alias Wardrik.Conversation
  alias Wardrik.Decision
  alias Wardrik.Definition
  alias Wardrik.DeploymentActivity
  alias Wardrik.Event
  alias Wardrik.Failure
  alias Wardrik.Forgotten
  alias Wardrik.Interrupt
  alias Wardrik.KnowledgeFile
  alias Wardrik.MCPServer
  alias Wardrik.MemoryHit
  alias Wardrik.Message
  alias Wardrik.Nodes
  alias Wardrik.NotifyTarget
  alias Wardrik.OAuthApp
  alias Wardrik.Page
  alias Wardrik.PolicyCheck
  alias Wardrik.PolicyEntry
  alias Wardrik.PolicyReplay
  alias Wardrik.Price
  alias Wardrik.Runs
  alias Wardrik.Runtime
  alias Wardrik.SealedSecret
  alias Wardrik.ServerAdded
  alias Wardrik.Suggestion
  alias Wardrik.Timeline
  alias Wardrik.Trigger
  alias Wardrik.Type
  alias Wardrik.WorkflowCheck
  alias Wardrik.WorkflowEntry
  alias Wardrik.WorkflowRun
  alias Wardrik.WorkflowSecrets
  alias Wardrik.WorkflowStats

  @snapshots ~w(agent.read agent.define agent.clear agent.instructions_set agent.context_set
                 agent.notify_set agent.describe)
  @decided ~w(agent.decide agent.approve agent.deny)
  @answered_nothing ~w(agent.cancel agent.forget agent.kill agent.file_delete knowledge.delete hook.broker hook.deliver
                       hook.deliver_with_secret workflows.deliver workflows.deliver_with_secret
                       secrets.put secrets.delete connections.disconnect)
  @triggers ~w(agent.trigger_set agent.trigger_remove agent.trigger_pause agent.trigger_resume)
  @pages ~w(agent.events events.list audit.list)

  @structs %{
    "channel.deliver" => ChannelResponse,
    "agent.authorization" => Authorization,
    "agent.timeline" => Timeline,
    "agent.runs" => Runs,
    "agent.policy_replay" => PolicyReplay,
    "agents.forget" => Forgotten,
    "deployment.activity" => DeploymentActivity,
    "deployment.nodes" => Nodes,
    "failures.get" => Failure,
    "deployment.runtime" => Runtime,
    "agent.runtime" => AgentRuntime,
    "agent.resolved" => AgentResolved,
    "agent.file_put" => AgentFile,
    "knowledge.put" => KnowledgeFile,
    "providers.put" => OAuthApp,
    "providers.remove" => OAuthApp,
    "servers.put" => ServerAdded,
    "servers.remove" => MCPServer,
    "connections.connect" => Connecting,
    "notify_targets.put" => NotifyTarget,
    "notify_targets.remove" => NotifyTarget,
    "policies.put" => PolicyEntry,
    "policies.remove" => PolicyEntry,
    "policies.check" => PolicyCheck,
    "prices.put" => Price,
    "prices.remove" => Price,
    "suggestions.get" => Suggestion,
    "suggestions.put" => Suggestion,
    "suggestions.accept" => Suggestion,
    "suggestions.decline" => Suggestion,
    "workflows.get" => WorkflowEntry,
    "workflows.put" => WorkflowEntry,
    "workflows.remove" => WorkflowEntry,
    "workflows.check" => WorkflowCheck,
    "workflows.secrets" => WorkflowSecrets,
    "workflows.run" => WorkflowRun,
    "workflow_runs.get" => WorkflowRun,
    "workflow_runs.cancel" => WorkflowRun,
    "workflow_runs.rerun" => WorkflowRun,
    "workflow_runs.stats" => WorkflowStats
  }

  @lists %{
    "agent.calls" => {"calls", Call, :from_json},
    "agent.files" => {"files", AgentFile, :from_json},
    "knowledge.list" => {"files", KnowledgeFile, :from_json},
    "knowledge.search" => {"hits", MemoryHit, :from_json},
    "secrets.list" => {"secrets", SealedSecret, :from_json},
    "providers.list" => {"providers", OAuthApp, :from_json},
    "servers.list" => {"servers", MCPServer, :from_json},
    "connections.list" => {"connections", Connection, :from_json},
    "notify_targets.list" => {"targets", NotifyTarget, :from_json},
    "policies.list" => {"policies", PolicyEntry, :from_json},
    "prices.list" => {"prices", Price, :from_json},
    "suggestions.list" => {"suggestions", Suggestion, :from_json},
    "workflows.list" => {"workflows", WorkflowEntry, :from_json},
    "workflow_runs.list" => {"runs", WorkflowRun, :from_json},
    "agent.memory_search" => {"hits", MemoryHit, :from_json},
    "agents.list" => {"agents", Agent, :from_summary},
    "conversations.list" => {"conversations", Conversation, :from_json},
    "interrupts.list" => {"interrupts", Interrupt, :from_listed}
  }

  @listed Map.keys(@lists)

  @doc "Returns the path segment for `value`: a string as given, or a struct's ID or name."
  @spec path(String.t() | struct()) :: String.t()
  def path(text) when is_binary(text), do: text
  def path(%Agent{id: id}), do: id
  def path(%Interrupt{id: id}), do: id
  def path(%Call{id: id}), do: id
  def path(%Trigger{name: name}), do: name

  @doc "Converts an Elixir caller's `input` to the operation's JSON input."
  @spec encode(String.t(), term()) :: map()
  def encode("agent.define", %Definition{} = definition), do: Definition.to_json(definition)

  def encode("agent.define", fields) do
    fields
    |> Definition.new!()
    |> Definition.to_json()
  end

  def encode("agent.ask", text) when is_binary(text), do: %{"content" => text}

  def encode("agent.decide", input) when is_list(input) do
    Map.new(input, fn
      {:decisions, decisions} -> {"decisions", Enum.map(decisions, &decision/1)}
      {key, value} -> {to_string(key), value}
    end)
  end

  def encode(_id, []), do: %{}
  def encode(_id, input), do: Type.json(input)

  @doc """
  Puts `opts`' `:conversation`, if set, into the JSON `input`.
  """
  @spec conversation(map(), keyword()) :: map()
  def conversation(input, opts) do
    case Keyword.validate!(opts, [:conversation]) do
      [conversation: conversation] when is_binary(conversation) ->
        Map.put(input, "conversation", conversation)

      _none ->
        input
    end
  end

  @doc """
  Converts a keyword `input` holding the path parameters `keys`, and any `:conversation`, to JSON.
  An `:interrupt` struct gives its `:agent` and `:conversation` where they're missing.
  Raises `KeyError` for a missing parameter and `ArgumentError` for an unknown key.
  """
  @spec encode_named_input(String.t(), keyword(), [atom()]) :: map()
  def encode_named_input(id, input, keys) do
    input = interrupt(input)
    path = Map.new(keys, &{Atom.to_string(&1), path(Keyword.fetch!(input, &1))})

    {held, rest} =
      input
      |> Keyword.drop(keys)
      |> Keyword.split(hold(id))

    id
    |> encode(rest)
    |> then(&validate_fields!(id, &1))
    |> Map.merge(path)
    |> conversation(held)
  end

  # An interrupt from `reply/4` or `interrupts.list` names its agent and conversation.
  defp interrupt(input) do
    case Keyword.get(input, :interrupt) do
      %Interrupt{agent: agent, conversation: conversation} when is_binary(agent) ->
        input
        |> Keyword.put_new(:agent, agent)
        |> then(&if(conversation, do: Keyword.put_new(&1, :conversation, conversation), else: &1))

      _other ->
        input
    end
  end

  defp hold(id) do
    case WardrikProtocol.operation(id) do
      %{conversation: nil} -> []
      _operation -> [:conversation]
    end
  end

  @doc """
  Returns the JSON `input` if it holds only the operation's own fields, or raises `ArgumentError`.
  """
  @spec validate_fields!(String.t(), map()) :: map()
  def validate_fields!(id, input) do
    case fields(WardrikProtocol.operation(id)) do
      :any ->
        input

      fields ->
        case Map.keys(input) -- fields do
          [] ->
            input

          unknown ->
            raise ArgumentError,
                  "unknown input #{inspect(unknown)} for #{id}, which takes #{inspect(fields)}"
        end
    end
  end

  @doc """
  Returns `operation`'s input fields, or `:any`. Path parameters and `conversation` aren't fields.
  """
  @spec fields(WardrikProtocol.operation()) :: [String.t()] | :any
  def fields(operation) do
    case operation.input do
      %{"additionalProperties" => false} = input ->
        Map.keys(input["properties"] || %{}) --
          ["conversation" | Wardrik.Operations.Functions.path(operation)]

      _open ->
        :any
    end
  end

  @doc "Converts the operation's JSON output to what an Elixir caller gets."
  @spec decode(String.t(), map() | nil) :: term()
  def decode(id, output) when id in @snapshots, do: {:ok, Agent.from_json(output)}

  def decode(id, %{"decisions" => decisions}) when id in @decided,
    do: {:ok, Enum.map(decisions, &Decision.from_json/1)}

  def decode(id, nil) when id in @answered_nothing, do: :ok
  def decode(id, output) when id in @pages, do: {:ok, Page.from_json(output)}
  def decode(id, output) when id in @triggers, do: {:ok, Trigger.from_json(output)}

  def decode(id, output) when is_map_key(@structs, id),
    do: {:ok, Map.fetch!(@structs, id).from_json(output)}

  def decode(id, output) when id in @listed do
    {key, type, read} = Map.fetch!(@lists, id)
    items = Map.fetch!(output, key)
    {:ok, Enum.map(items, &apply(type, read, [&1]))}
  end

  def decode(id, %{"agent" => agent}) when id in ~w(agent.spawn agent.stop agent.move),
    do: {:ok, Agent.from_summary(agent)}

  def decode("agent.ask", %{"message" => message}), do: {:ok, Message.from_json(message)}

  def decode("agent.definition", %{"definition" => definition, "missing" => missing}),
    do: {:ok, Definition.from_json(definition), missing}

  def decode("agent.file", %{"file" => file, "content" => content}),
    do: {:ok, AgentFile.from_json(file), content}

  def decode("knowledge.read", %{"file" => file, "content" => content}),
    do: {:ok, KnowledgeFile.from_json(file), content}

  def decode("agents.cancel", %{"cancelled" => cancelled}), do: {:ok, cancelled}
  def decode("events.head", %{"cursor" => cursor}), do: {:ok, cursor}
  def decode("deployment.reload", %{"reloaded" => nodes}), do: {:ok, nodes}

  @doc "Converts a streamed event and its cursor to `{%Wardrik.Event{}, cursor}`."
  @spec event({map(), String.t()}) :: {Event.t(), String.t()}
  def event({event, cursor}), do: {Event.from_json(event), cursor}

  @doc """
  Decodes the stream of operation `id`: a timeline's changes as maps, a workflow run's changes as
  `%Wardrik.WorkflowRun{}`, and events as `{%Wardrik.Event{}, cursor}` pairs.
  """
  @spec decode_stream(String.t(), Enumerable.t()) :: Enumerable.t()
  def decode_stream("agent.timeline", stream), do: Stream.map(stream, &elem(&1, 0))

  def decode_stream("workflow_runs.get", stream),
    do: Stream.map(stream, &decode_run/1)

  def decode_stream(_id, stream), do: Stream.map(stream, &event/1)

  defp decode_run({run, _cursor}) do
    {:ok, run} = decode("workflow_runs.get", run)
    run
  end

  defp decision({id, :approve}), do: %{"id" => id, "decision" => "approve"}

  defp decision({id, {:approve, note}}),
    do: %{"id" => id, "decision" => "approve", "note" => note}

  defp decision({id, {:deny, reason}}),
    do: %{"id" => id, "decision" => "reject", "reason" => reason}
end
