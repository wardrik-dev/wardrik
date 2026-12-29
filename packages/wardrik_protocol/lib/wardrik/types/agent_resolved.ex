defmodule Wardrik.AgentResolved do
  @moduledoc """
  Everything that an agent gets from the app that runs it: the user it works for, its policies,
  MCP servers, notify targets, channels, workspaces and shared knowledge.

  `Wardrik.Agent.resolved/2` returns it. The app's resolver decides most of it: see [Connect
  agents to your users](https://hexdocs.pm/wardrik/users-and-agents.html).
  """

  use Wardrik.Type,
    schema: ["agent_resolved"],
    fields: [
      agent: "agent",
      principal: "principal",
      servers: "servers",
      capabilities: "capabilities",
      policy: "policy",
      policies: "policies",
      defaults: "defaults",
      notify: "notify",
      channels: "channels",
      workspaces: "workspaces",
      knowledge: "knowledge"
    ]
end
