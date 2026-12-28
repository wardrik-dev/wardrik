defmodule Wardrik.Catalog do
  @moduledoc false

  alias Wardrik.Operations.Agent
  alias Wardrik.Operations.Agents
  alias Wardrik.Operations.Broker
  alias Wardrik.Operations.Channels
  alias Wardrik.Operations.Connections
  alias Wardrik.Operations.Deployment
  alias Wardrik.Operations.Failures
  alias Wardrik.Operations.Files
  alias Wardrik.Operations.Knowledge
  alias Wardrik.Operations.Lifecycle
  alias Wardrik.Operations.NotifyTargets
  alias Wardrik.Operations.Policies
  alias Wardrik.Operations.PolicyReplay
  alias Wardrik.Operations.Prices
  alias Wardrik.Operations.Providers
  alias Wardrik.Operations.Resolved
  alias Wardrik.Operations.Runtime
  alias Wardrik.Operations.Secrets
  alias Wardrik.Operations.Servers
  alias Wardrik.Operations.Suggestions
  alias Wardrik.Operations.Triggers
  alias Wardrik.Operations.WorkflowRuns
  alias Wardrik.Operations.Workflows
  alias Wardrik.Operations.WorkflowStats

  @enforce_keys [:operations, :handlers, :streams]
  defstruct @enforce_keys

  @type handler() :: (Wardrik.Scope.t(), map() -> {:ok, term()} | {:error, Wardrik.Error.t()})

  @type t() :: %__MODULE__{
          operations: %{String.t() => {WardrikProtocol.operation(), JSV.Root.t()}},
          handlers: %{String.t() => handler()},
          streams: %{String.t() => handler()}
        }

  @operations Map.new(WardrikProtocol.operations(), &{&1.id, {&1, JSV.build!(&1.input)}})

  @doc "Returns the catalog of Wardrik's own operations."
  @spec new() :: t()
  def new do
    %__MODULE__{
      operations: @operations,
      handlers: %{
        "agents.list" => &Agents.list/2,
        "conversations.list" => &Wardrik.Operations.Conversations.list/2,
        "interrupts.list" => &Agents.interrupts/2,
        "events.list" => &Agents.events/2,
        "events.head" => &Agents.head/2,
        "agent.read" => &Agent.read/2,
        "agent.ask" => &Agent.ask/2,
        "agent.decide" => &Agent.decide/2,
        "agent.approve" => &Agent.approve/2,
        "agent.deny" => &Agent.deny/2,
        "agent.authorization" => &Agent.authorization/2,
        "agent.cancel" => &Agent.cancel/2,
        "agent.events" => &Agent.events/2,
        "agent.timeline" => &Agent.timeline/2,
        "agent.runs" => &Agent.runs/2,
        "agent.policy_replay" => &PolicyReplay.replay/2,
        "agent.define" => &Lifecycle.define/2,
        "agent.definition" => &Lifecycle.definition/2,
        "agent.instructions_set" => &Lifecycle.revise/2,
        "agent.context_set" => &Lifecycle.revise/2,
        "agent.notify_set" => &Lifecycle.revise/2,
        "agent.describe" => &Lifecycle.revise/2,
        "agent.forget" => &Lifecycle.forget/2,
        "agent.spawn" => &Lifecycle.spawn/2,
        "agent.stop" => &Lifecycle.stop/2,
        "agent.clear" => &Lifecycle.clear/2,
        "agent.calls" => &Lifecycle.calls/2,
        "agent.kill" => &Lifecycle.kill/2,
        "agents.cancel" => &Agents.cancel/2,
        "agent.trigger_set" => &Triggers.set/2,
        "agent.trigger_pause" => &Triggers.pause/2,
        "agent.trigger_resume" => &Triggers.resume/2,
        "agent.trigger_remove" => &Triggers.remove/2,
        "hook.deliver" => &Triggers.deliver/2,
        "hook.broker" => &Broker.deliver/2,
        "deployment.reload" => &Deployment.reload/2,
        "deployment.activity" => &Deployment.activity/2,
        "deployment.nodes" => &Deployment.nodes/2,
        "failures.get" => &Failures.get/2,
        "deployment.runtime" => &Runtime.deployment/2,
        "agent.runtime" => &Runtime.agent/2,
        "agent.resolved" => &Resolved.agent/2,
        "agent.files" => &Files.list/2,
        "agent.file" => &Files.read/2,
        "agent.memory_search" => &Files.memory_search/2,
        "knowledge.list" => &Knowledge.list/2,
        "knowledge.read" => &Knowledge.read/2,
        "knowledge.search" => &Knowledge.search/2,
        "knowledge.put" => &Knowledge.put/2,
        "knowledge.delete" => &Knowledge.delete/2,
        "providers.list" => &Providers.list/2,
        "providers.put" => &Providers.put/2,
        "providers.remove" => &Providers.remove/2,
        "connections.list" => &Connections.list/2,
        "connections.connect" => &Connections.connect/2,
        "connections.disconnect" => &Connections.disconnect/2,
        "notify_targets.list" => &NotifyTargets.list/2,
        "notify_targets.put" => &NotifyTargets.put/2,
        "notify_targets.remove" => &NotifyTargets.remove/2,
        "policies.list" => &Policies.list/2,
        "policies.check" => &Policies.check/2,
        "policies.put" => &Policies.put/2,
        "policies.remove" => &Policies.remove/2,
        "prices.list" => &Prices.list/2,
        "prices.put" => &Prices.put/2,
        "prices.remove" => &Prices.remove/2,
        "workflows.list" => &Workflows.list/2,
        "workflows.get" => &Workflows.get/2,
        "workflows.secrets" => &Workflows.secrets/2,
        "workflows.check" => &Workflows.check/2,
        "workflows.put" => &Workflows.put/2,
        "workflows.remove" => &Workflows.remove/2,
        "workflows.run" => &Workflows.run/2,
        "workflows.deliver" => &Workflows.deliver/2,
        "suggestions.list" => &Suggestions.list/2,
        "suggestions.get" => &Suggestions.get/2,
        "suggestions.put" => &Suggestions.put/2,
        "suggestions.accept" => &Suggestions.accept/2,
        "suggestions.decline" => &Suggestions.decline/2,
        "workflow_runs.list" => &WorkflowRuns.list/2,
        "workflow_runs.get" => &WorkflowRuns.get/2,
        "workflow_runs.cancel" => &WorkflowRuns.cancel/2,
        "workflow_runs.rerun" => &WorkflowRuns.rerun/2,
        "workflow_runs.stats" => &WorkflowStats.stats/2,
        "secrets.list" => &Secrets.list/2,
        "servers.list" => &Servers.list/2,
        "servers.put" => &Servers.put/2,
        "servers.remove" => &Servers.remove/2,
        "secrets.put" => &Secrets.put/2,
        "secrets.delete" => &Secrets.delete/2,
        "agent.file_put" => &Files.put/2,
        "agent.file_delete" => &Files.delete/2,
        "agent.move" => &Deployment.move/2,
        "hook.deliver_with_secret" => &Triggers.deliver/2,
        "workflows.deliver_with_secret" => &Workflows.deliver/2,
        "channel.deliver" => &Channels.deliver/2,
        "agents.forget" => &Agents.forget/2,
        "audit.list" => &Deployment.audit/2
      },
      streams: %{
        "events.list" => &Agents.stream/2,
        "agent.events" => &Agent.stream/2,
        "agent.timeline" => &Agent.follow_timeline/2,
        "workflow_runs.get" => &WorkflowRuns.follow/2
      }
    }
  end

  @doc "Returns the operation `id` with its compiled input schema, or `:error`."
  @spec fetch(t(), String.t()) :: {:ok, {WardrikProtocol.operation(), JSV.Root.t()}} | :error
  def fetch(%__MODULE__{operations: operations}, id), do: Map.fetch(operations, id)
end
