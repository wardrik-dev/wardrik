defmodule WardrikWeb.AgentChangesTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  defp ask(id), do: for({^id, input} <- Server.list_asks(), do: input)

  test "edits a definition and keeps its triggers", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=definition")
    assert render(view) =~ "Triage issues."

    view
    |> element("button", "Edit")
    |> render_click()

    view
    |> form("#definition-form", %{"input" => %{"model" => "zai:glm-5"}})
    |> render_change()

    view
    |> form("#definition-form")
    |> render_submit()

    asked = ask("agent.define")

    assert %{"agent" => "triage", "model" => "zai:glm-5", "triggers" => [%{"name" => "sweep"}]} =
             List.last(asked)
  end

  test "offers models by name, and keeps the agent's own when it isn't listed", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=definition")

    view
    |> element("button", "Edit")
    |> render_click()

    assert has_element?(view, "#f-model-picker option[value='zai:glm-5']", "Z.AI: GLM-5")
    assert has_element?(view, "#f-model-picker option[value='zai:glm'][selected]", "zai:glm")

    {:ok, new, _html} = live(conn, "/ops/new")
    assert has_element?(new, "#f-model-picker option[value='zai:glm-5']", "Z.AI: GLM-5")
  end

  test "copies an agent that a file defines, without its triggers", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/filed?tab=definition")

    assert html =~ "A file in <code>agents/</code> defines this agent"
    refute has_element?(view, "button", "Edit")

    view
    |> element("button", "Save as new agent")
    |> render_click()

    assert has_element?(view, "#f-id[value=filed-2]")

    view
    |> form("#definition-form", %{"agent_id" => "filed-copy"})
    |> render_submit()

    assert_redirect(view, "/ops/agents/filed-copy")
    assert [copied] = for(%{"agent" => "filed-copy"} = input <- ask("agent.define"), do: input)
    assert %{"model" => "zai:glm"} = copied
    refute Map.has_key?(copied, "triggers")
  end

  test "offers Delete only for an agent that no file defines", %{conn: conn} do
    {:ok, filed, _html} = live(conn, "/ops/agents/filed")
    refute has_element?(filed, "button[phx-click=forget]")

    {:ok, triage, _html} = live(conn, "/ops/agents/triage")
    assert has_element?(triage, "button[phx-click=forget]")
  end

  test "adds and removes triggers", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/triage?tab=triggers")
    assert html =~ "sweep"

    view
    |> element("button", "Add trigger")
    |> render_click()

    view
    |> form("#trigger-form", %{
      "input" => %{"trigger" => "daily", "every" => "0 9 * * *", "prompt" => "Report."}
    })
    |> render_submit()

    set = ask("agent.trigger_set")

    assert %{"agent" => "triage", "trigger" => "daily", "every" => "0 9 * * *"} = List.last(set)

    view
    |> element("button", "Remove")
    |> render_click()

    removed = ask("agent.trigger_remove")
    assert %{"agent" => "triage", "trigger" => "sweep"} = List.last(removed)
  end

  test "pauses a trigger", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=triggers")

    view
    |> element("button", "Pause")
    |> render_click()

    paused = ask("agent.trigger_pause")
    assert %{"agent" => "triage", "trigger" => "sweep"} = List.last(paused)
    assert render(view) =~ "Paused sweep."
  end

  test "moves and forgets an agent", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")

    view
    |> form("#move-form", %{"node" => "b@host"})
    |> render_submit()

    moved = ask("agent.move")
    assert %{"agent" => "triage", "node" => "b@host"} = List.last(moved)

    assert {:error, {:live_redirect, %{to: "/ops"}}} =
             view
             |> element("button", "Delete")
             |> render_click()

    forgotten = ask("agent.forget")
    assert %{"agent" => "triage"} = List.last(forgotten)
  end

  test "defines a new agent", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/new")

    html =
      view
      |> form("#new-agent", %{"agent_id" => ""})
      |> render_submit()

    assert html =~ "Enter an agent ID."

    assert {:error, {:live_redirect, %{to: "/ops/agents/scout?tab=definition"}}} =
             view
             |> form("#new-agent", %{
               "agent_id" => "scout",
               "input" => %{"model" => "zai:glm-5", "tools" => "web_search\nfiles"}
             })
             |> render_submit()

    asked = ask("agent.define")

    assert %{"agent" => "scout", "model" => "zai:glm-5", "tools" => ["web_search", "files"]} =
             List.last(asked)
  end

  test "creates a daemon's agent by name, for the owner the person chooses", %{conn: conn} do
    Process.register(self(), :create_test)
    {:ok, view, html} = live(conn, "/daemon/new")
    assert html =~ "The new agent&#39;s name."

    assert view
           |> form("#new-agent", %{"agent_id" => "taken"})
           |> render_submit() =~ "acme has an agent called taken already."

    view
    |> form("#new-agent", %{
      "agent_id" => "scout",
      "owner" => "acme/@ana",
      "input" => %{"model" => "zai:glm-5"}
    })
    |> render_submit()

    assert_redirect(view, "/daemon/agents/agt_1?tab=definition")

    assert_received {:created,
                     %{"owner" => "acme/@ana", "name" => "scout", "model" => "zai:glm-5"}}
  end

  test "copies an agent of a daemon under its name", %{conn: conn} do
    Process.register(self(), :create_test)
    {:ok, view, _html} = live(conn, "/daemon/agents/filed?tab=definition")

    view
    |> element("button", "Save as new agent")
    |> render_click()

    view
    |> form("#definition-form", %{"agent_id" => "filed-copy"})
    |> render_submit()

    assert_redirect(view, "/daemon/agents/agt_1")
    assert_received {:created, %{"owner" => "acme", "name" => "filed-copy"} = input}
    refute Map.has_key?(input, "triggers")
  end

  test "edits a trigger, renames it and checks its name", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=triggers")

    view
    |> element("button", "Edit")
    |> render_click()

    view
    |> element("#trigger-form button", "Cancel")
    |> render_click()

    view
    |> element("button", "Edit")
    |> render_click()

    view
    |> form("#trigger-form", %{"input" => %{"trigger" => "", "every" => "0 * * * *"}})
    |> render_change()

    view
    |> form("#trigger-form", %{"input" => %{"trigger" => "", "every" => "0 * * * *"}})
    |> render_submit()

    assert render(view) =~ "Enter a trigger name."

    view
    |> form("#trigger-form", %{"input" => %{"trigger" => "hourly", "every" => "0 * * * *"}})
    |> render_submit()

    assert render(view) =~ "Saved hourly."
    set = ask("agent.trigger_set")
    assert %{"trigger" => "hourly"} = List.last(set)
    removed = ask("agent.trigger_remove")
    assert %{"trigger" => "sweep"} = List.last(removed)
  end

  test "shows a one-off trigger and keeps every field when it is saved unchanged", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/planner?tab=triggers")

    assert html =~ "once"
    assert html =~ "2026-12-27T09:00 · Europe/Berlin"

    view
    |> element("button", "Edit")
    |> render_click()

    view
    |> form("#trigger-form")
    |> render_submit()

    set = ask("agent.trigger_set")

    assert %{
             "agent" => "planner",
             "trigger" => "kickoff",
             "at" => "2026-12-27T09:00",
             "timezone" => "Europe/Berlin",
             "ask_in" => "cnv_week",
             "history" => "clear"
           } = List.last(set)
  end

  test "shortens feed URLs and says a webhook runs on request", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/ops/agents/watcher?tab=triggers")

    assert html =~ "github.com/…/releases.atom · every 1h"
    assert html =~ ~s(title="https://github.com/wardrik-dev/wardrik/releases.atom · every 1h")
    assert html =~ "on request"
  end

  test "asks, denies, and runs an agent's actions", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=timeline")

    view
    |> form(".composer", %{"content" => "Any news?"})
    |> render_submit()

    asks = ask("agent.ask")
    assert %{"agent" => "triage"} = List.last(asks)

    render_click(view, "deny", %{"interrupt" => "toolu_1"})
    assert [_ | _] = ask("agent.deny")

    for action <- ~w(cancel stop clear spawn) do
      assert render_click(view, action, %{}) =~ "flash info"
      assert [%{"agent" => "triage"} | _rest] = ask("agent." <> action)
    end

    render_click(view, "kill", %{"call" => "toolu_1"})
    killed = ask("agent.kill")
    assert %{"call" => "toolu_1"} = List.last(killed)
    render_click(view, "move", %{"node" => ""})
  end
end
