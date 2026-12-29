defmodule Wardrik.Authorizer.Request do
  @moduledoc """
  One question for your app's permission check: may this user take this action on this agent?
  `c:Wardrik.Authorizer.authorize/2` gets it.

  It says who asks (`principal`), what they want to do (`action`), and to what (`resource`).
  [Connect agents to your users](users-and-agents.md) shows an authorizer that reads it.

      %Wardrik.Authorizer.Request{
        principal: %Wardrik.Principal{id: "user_42"},
        actor: {:agent, "agt_01JF8"},
        action: "agent.ask",
        resource: {:agent, "agt_01JF9"},
        scope: scope
      }

  ## Fields

    * `:principal` - who it's for. The field matches RFC 8693's `sub`.
    * `:actor` - who acts for them, or `nil` for the principal itself. The field matches RFC
      8693's `act`. The actor is one of these:
      * `{:agent, id}` - an agent's tools, or its answer to another agent. The principal is its
        resolved one.
      * `{:channel, name}` - a chat member by the name `Wardrik.Chat.Identities` gives them, or the
        installation's owner for what the channel does itself.
      * `{:workflow, run_id}` - a workflow run's steps and jobs. The principal is whom the run
        acts for.
      * `{:trigger, reference}` - a workflow's schedule or webhook starting a run, with the
        workflow named as `"OWNER:NAME"`. The principal is whoever saved the workflow last, or
        `"deployment"` for a workflow in Wardrik's `:workflows` option.
    * `:action` - as `"agent.ask"`.
    * `:resource` - `{:agent, id}`, `{:deployment, name}`, or another `{kind, id}` your app checks.
    * `:scope` - the `Wardrik.Scope`.
    * `:context` - the scope's context. A channel gives `:installation`, and `:asked_by` when
      deciding. An operation on a conversation gives `:conversation`; its resource is the agent.
  """

  alias Wardrik.Principal
  alias Wardrik.Scope

  @enforce_keys [:principal, :action, :resource, :scope]
  defstruct [:principal, :actor, :action, :resource, :scope, context: %{}]

  @typedoc "What an action acts on, by kind and ID."
  @type resource() ::
          {:agent, String.t()}
          | {:deployment, String.t()}
          | {atom(), String.t()}

  @type t() :: %__MODULE__{
          principal: Principal.t(),
          actor: Scope.actor(),
          action: String.t(),
          resource: resource(),
          scope: Scope.t(),
          context: map()
        }
end
