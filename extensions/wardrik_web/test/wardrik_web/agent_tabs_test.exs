defmodule WardrikWeb.AgentTabsTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.AgentTabs

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  test "lists the tabs that the agent's page shows, after the extensions' tabs", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")
    assert has_element?(view, ~s(.tabs a:first-child[href="/overview/triage"]), "Overview")

    for {_tab, label} <- AgentTabs.list(nil),
        do: assert(has_element?(view, ".tabs a", label))
  end

  test "leaves the Conversations tab out for one conversation" do
    conversations = {"conversations", "Conversations"}
    all = AgentTabs.list(nil)
    one = AgentTabs.list("main")
    assert conversations in all
    refute conversations in one
  end
end
