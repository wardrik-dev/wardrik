defmodule WardrikWeb.AgentTabs do
  @moduledoc """
  The tabs of an agent's page, for an app that links to them from its own page about the agent.

  An agent's page is `agents/<agent ID>` under the dashboard's path, and its `tab` parameter names
  the tab:

      for {tab, label} <- WardrikWeb.AgentTabs.list(nil),
          do: {label, "/wardrik/agents/triage?tab=\#{tab}"}

  To add a link back to your page before these tabs, see `c:WardrikWeb.Extension.tabs/2`.
  """

  @tabs [
    {"runs", "Runs"},
    {"timeline", "Timeline"},
    {"conversations", "Conversations"},
    {"waiting", "Waiting calls"},
    {"calls", "Running calls"},
    {"files", "Files"},
    {"knowledge", "Knowledge"},
    {"triggers", "Triggers"},
    {"definition", "Definition"},
    {"access", "Access"},
    {"events", "Events"}
  ]

  @doc """
  Returns each tab's name and label, in order.

  The page of one `conversation` has no Conversations tab. A `nil` conversation is the page of all the
  agent's conversations.
  """
  @spec list(String.t() | nil) :: [{String.t(), String.t()}]
  def list(conversation) do
    @tabs
    |> drop_tab("access", WardrikProtocol.operation("agent.resolved") == nil)
    |> drop_tab("conversations", conversation != nil)
  end

  defp drop_tab(tabs, tab, true), do: List.keydelete(tabs, tab, 0)
  defp drop_tab(tabs, _tab, false), do: tabs
end
