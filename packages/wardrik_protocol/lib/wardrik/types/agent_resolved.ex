defmodule Wardrik.AgentResolved do
  @moduledoc """
  What an agent gets from the app that runs it: who it works for, its policies, MCP servers,
  notify targets, channels, workspaces and shared knowledge.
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
