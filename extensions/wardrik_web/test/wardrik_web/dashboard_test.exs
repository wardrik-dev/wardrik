defmodule WardrikWeb.DashboardTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    conn = Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})
    %{conn: conn}
  end

  test "sends a person the resolver refuses to sign in" do
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(build_conn(), "/ops")
  end

  test "lists agents, with the extension's panel and page", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops")

    assert html =~ "triage"
    assert html =~ "Panel sees 2 agents"
    assert has_element?(view, "a.nav", "Extra")
    assert has_element?(view, ".side details#menu-for-agents:not([open]) .nav", "Knowledge")
    assert has_element?(view, ".side details#menu-for-developers .nav", "MCP servers")

    for page <- WardrikWeb.SettingPage.all(),
        do: assert(has_element?(view, ~s(.side a.nav[href="/ops/#{page.path}"]), page.label))

    html =
      view
      |> element("form.filters")
      |> render_change(%{"only" => "idle"})

    assert html =~ "digest"

    html =
      view
      |> element("form.filters")
      |> render_change(%{"only" => "idle"})

    refute html =~ ">triage<"

    {:ok, _extra, extra} = live(conn, "/ops/x/extra")
    assert extra =~ "Extra page for ana"
  end

  test "approves a call from an agent's timeline", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/triage?tab=timeline")

    assert html =~ "File the flaky test"
    assert html =~ "Open an issue?"

    view
    |> form(".ask form", %{"note" => "ok"})
    |> render_submit()

    assert {"agent.approve", %{"agent" => "triage", "interrupt" => "toolu_1", "note" => "ok"}} in Server.list_asks()
  end

  test "shows a sign-in button where a call answers a sign-in link", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=timeline")

    assert has_element?(
             view,
             ~s(.step .surface a.btn.primary[href="https://auth.test/authorize?state=s"]),
             "Sign in to trading"
           )

    assert has_element?(view, ".step .surface .a2ui-text.sub", "Enter the code WXYZ-1234 there.")
  end

  test "says who answered each call that waited, and what they said", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=timeline")

    assert has_element?(view, ".step.decision.approved", "Ana approved github/search.")
    assert has_element?(view, ".step.decision.approved .said", "Only open issues.")

    assert has_element?(
             view,
             ".step.decision.expired",
             "Nobody answered in time, so the call was rejected."
           )

    assert has_element?(view, ".step.decision.expired .said", "Nobody answered within an hour.")
  end

  test "shows what an agent knows, and searches its memory and shared knowledge", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=knowledge")

    assert has_element?(view, ".knowledge-tab .instructions", "Triage issues.")

    assert has_element?(
             view,
             ~s(.knowledge-tab a[href="/ops/knowledge?file=AGENTS.md&owner=acme"])
           )

    assert has_element?(view, "#shared-knowledge-acme summary", "acme")

    html =
      view
      |> element(".knowledge-tab form")
      |> render_submit(%{"query" => "deploys"})

    assert html =~ "Posted the launch."
    assert html =~ "acme deploys on Tuesdays."
    assert {"knowledge.search", %{"owner" => "acme", "query" => "deploys"}} in Server.list_asks()
  end

  test "shows the error an operation answers", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/ops/agents/missing")
    assert html =~ "There&#39;s no such agent."
  end

  test "rejects from the approvals page", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/approvals")

    view
    |> element("button", "Reject")
    |> render_click()

    assert {"agent.deny", %{"agent" => "triage", "interrupt" => "toolu_1"}} in Server.list_asks()
  end

  test "accepts and declines suggestions on the approvals page", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/approvals")
    assert html =~ "Total your invoices each week."
    assert html =~ "38 of the 96 emails I sorted were invoices."
    assert html =~ "for Ana Silva"
    assert has_element?(view, ~s(.suggestion [title="triage"]), "Suggested by Triage desk")

    html =
      view
      |> element("button", "Accept")
      |> render_click()

    assert html =~ "Accepted. Its steps ran."
    accepted = %{"owner" => "acme/@ana", "name" => "invoice-total"}
    assert {"suggestions.accept", accepted} in Server.list_asks()

    html =
      view
      |> element(".suggestion form")
      |> render_submit(%{"note" => "Not yet."})

    assert html =~ "Declined."
    declined = Map.put(accepted, "note", "Not yet.")
    assert {"suggestions.decline", declined} in Server.list_asks()
  end

  test "runs any operation from its form", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/operations/deployment.nodes")

    html =
      view
      |> form("#operation-form")
      |> render_submit()

    assert html =~ "a@host"

    {:ok, view, _html} = live(conn, "/ops/operations/agent.ask")

    html =
      view
      |> form("#operation-form")
      |> render_submit(%{"input" => %{"agent" => "triage", "content" => "Hi"}})

    assert html =~ "m2"
    assert {"agent.ask", %{"agent" => "triage", "content" => "Hi"}} in Server.list_asks()
  end

  test "decides several calls with groups added to the form", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/operations/agent.decide")

    view
    |> element("button", "Add decisions")
    |> render_click()

    view
    |> element("button", "Add decisions")
    |> render_click()

    view
    |> form("#operation-form", %{
      "input" => %{
        "agent" => "triage",
        "decisions" => %{
          "0" => %{"id" => "toolu_1", "decision" => "approve"},
          "1" => %{"id" => "toolu_2", "decision" => "reject", "reason" => "No."}
        }
      }
    })
    |> render_submit()

    assert {"agent.decide",
            %{
              "agent" => "triage",
              "decisions" => [
                %{"id" => "toolu_1", "decision" => "approve"},
                %{"id" => "toolu_2", "decision" => "reject", "reason" => "No."}
              ]
            }} in Server.list_asks()
  end

  test "keeps operations other systems call apart, and finds operations", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/operations")
    assert html =~ "Called by webhooks and chat apps"
    assert html =~ "hook.deliver"

    html =
      view
      |> form("#operations-filter", %{"query" => "trigger"})
      |> render_change()

    assert html =~ "agent.trigger_set"
    refute html =~ "agents.list"

    {:ok, _view, html} = live(conn, "/ops/operations/hook.deliver")
    assert html =~ "Webhooks and chat apps call this operation"
  end

  test "serves its assets", %{conn: conn} do
    {js, css} = WardrikWeb.Assets.names()
    assert response(get(conn, "/ops/assets/" <> js), 200) =~ "LiveSocket"
    assert response(get(conn, "/ops/assets/" <> css), 200) =~ ":root"
    assert response(get(conn, "/ops/assets/nope.js"), 404)
  end

  test "follows a stream and shows a run's error", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/operations/events.list")
    render_click(view, "follow", %{"input" => %{"agents" => "triage"}})
    render_change(view, "change", %{"input" => %{"agents" => "triage"}})
    assert render_click(view, "run", %{"input" => %{"agents" => "triage"}}) =~ "Not in this test."
  end

  test "shows the newest audit entries first and pages through older ones", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/audit")
    assert html =~ "agent.defined"
    assert has_element?(view, "#event-a1 .preview", "Ana Silva · Triage desk")
    assert has_element?(view, "#event-a0 .type", "interrupt.decided (rejected)")
    assert has_element?(view, "#event-a0 .preview", "app:tok_1")
    refute has_element?(view, "button", "Show newer")

    view
    |> element("button", "Show older")
    |> render_click()

    assert has_element?(view, "#event-oldest")
    refute has_element?(view, "#event-a1")
    refute has_element?(view, "button", "Show older")

    view
    |> element("button", "Show newer")
    |> render_click()

    assert has_element?(view, "#event-a1")
    refute has_element?(view, "#event-oldest")

    newest = %{"limit" => 100, "order" => "newest"}
    assert {"audit.list", newest} in Server.list_asks()
    assert {"audit.list", Map.put(newest, "ending_before", 1)} in Server.list_asks()
  end

  test "lists nodes and reloads definitions", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/nodes")
    assert html =~ "wardrik@box1"
    assert has_element?(view, ".tile", "Working")
    assert has_element?(view, ".tile", "Waiting on a person")
    refute has_element?(view, ".tile", "Running")
    assert render_click(view, "reload", %{}) =~ "Reloaded agent definitions."
    send(view.pid, :refresh)
    assert render(view) =~ "wardrik@box1"
  end

  test "opens an agent on its runs, and a conversation on its timeline", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/triage")
    assert html =~ "The model timed out."
    assert has_element?(view, ~s(.tabs a.on), "Runs")
    refute has_element?(view, ".composer")

    {:ok, view, _html} = live(conn, "/ops/agents/triage?conversation=main")
    assert has_element?(view, ~s(.tabs a.on), "Timeline")
  end

  test "lists an agent's conversations, and its runs across them", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/digest?tab=conversations")
    thread = "slack.T0123.C024BE91L.1794787200.000100"

    assert has_element?(
             view,
             ~s(a[href="/ops/agents/digest?conversation=#{thread}"]),
             "Digest for day 0"
           )

    assert has_element?(view, ~s(a[href="/ops/agents/digest?conversation=#{thread}&tab=runs"]))

    {:ok, view, _html} = live(conn, "/ops/agents/triage")
    assert has_element?(view, ~s(td a[href="/ops/agents/triage?conversation=C1"]), "C1")

    assert has_element?(
             view,
             ~s(td.lead a[href="/ops/agents/triage?conversation=C1&run=r2&tab=runs"])
           )

    assert has_element?(view, "td span.sub", "its own")

    {:ok, view, _html} = live(conn, "/ops/agents/triage?conversation=C1")
    refute has_element?(view, ".tabs a", "Conversations")
  end

  test "links a trigger to its runs, and its last run", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")
    assert has_element?(view, ~s(a[href="/ops/agents/triage?tab=runs&trigger=sweep"]), "sweep")

    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=runs&trigger=sweep")
    assert has_element?(view, ".card header", "Runs that sweep started")

    assert {"agent.runs",
            %{"agent" => "triage", "trigger" => "sweep", "all_conversations" => true}} in Server.list_asks()

    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=triggers")
    assert has_element?(view, ~s(a[href="/ops/agents/triage?conversation=C1&run=r2&tab=runs"]))

    assert has_element?(
             view,
             ~s(td a[href="/ops/agents/triage?tab=runs&trigger=sweep"]),
             "All its runs"
           )
  end

  test "opens the run of a running call, and of an event", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=calls")
    assert has_element?(view, ~s(a[href="/ops/agents/triage?run=r1&tab=runs"]), "Open its run")

    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=events")
    run = "0af7651916cd43dd8448eb211c80319c"

    assert has_element?(
             view,
             ~s(a.run[href="/ops/agents/triage?conversation=C1&run=#{run}&tab=runs"])
           )
  end

  test "shows the newest events of all the agent's conversations", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=events")

    assert has_element?(view, ~s(#event-e9 a[href="/ops/agents/triage?conversation=C1"]), "C1")

    assert {"events.list", %{"agents" => ["triage"], "order" => "newest", "limit" => 100}} in Server.list_asks()

    assert {"events.list", %{"agents" => ["triage"], "after" => "c0"}} in Server.list_streams()

    {:ok, view, _html} = live(conn, "/ops/agents/triage?conversation=C1&tab=events")
    refute has_element?(view, "#event-e9")

    assert {"agent.events",
            %{"agent" => "triage", "conversation" => "C1", "order" => "newest", "limit" => 100}} in Server.list_asks()
  end

  test "pages through the agent's older events", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=events")
    refute has_element?(view, "button", "Show newer")

    view
    |> element("button", "Show older")
    |> render_click()

    assert has_element?(view, "#event-e8")
    refute has_element?(view, "#event-e9")
    refute has_element?(view, "button", "Show older")

    send(view.pid, {WardrikWeb.Follow, :reload})
    assert has_element?(view, "#event-e8")

    view
    |> element("button", "Show newer")
    |> render_click()

    assert has_element?(view, "#event-e9")
    refute has_element?(view, "button", "Show newer")
  end

  test "pages through the agent's runs, and keeps the page when a run opens", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/busy")
    assert has_element?(view, ".stat b", "150")
    assert has_element?(view, ~s(#agent-page a[href*="run=n100&"]))
    refute has_element?(view, ~s(#agent-page a[href*="run=n101&"]))

    view
    |> element("button", "Show older")
    |> render_click()

    refute has_element?(view, ~s(#agent-page a[href*="run=n100&"]))
    refute has_element?(view, "button", "Show older")

    view
    |> element(~s(#agent-page a[href*="run=n101&"]))
    |> render_click()

    assert has_element?(view, ~s(#agent-page tr.on a[href*="run=n101&"]))

    view
    |> element("button", "Show newer")
    |> render_click()

    assert has_element?(view, ~s(#agent-page a[href*="run=n1&"]))
  end

  test "pages through the agent's conversations", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/busy?tab=conversations")
    assert has_element?(view, "#agent-page", "Newest chat")

    view
    |> element("button", "Show older")
    |> render_click()

    assert has_element?(view, "#agent-page", "Oldest chat")
    refute has_element?(view, "#agent-page", "Newest chat")
    refute has_element?(view, "button", "Show older")

    view
    |> element(".tabs a", "Runs")
    |> render_click()

    refute has_element?(view, "button", "Show newer")
  end

  test "offers no older events at the start of a conversation's log", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?conversation=C1&tab=events")
    assert has_element?(view, "#event-e1")
    refute has_element?(view, "button", "Show older")
    refute has_element?(view, "button", "Show newer")
  end

  test "shows what all the agent's conversations do now", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")

    assert has_element?(
             view,
             ~s(.doing a[href="/ops/agents/triage?conversation=C1"]),
             "Release 1.2 is out"
           )

    {:ok, view, _html} = live(conn, "/ops/agents/triage?conversation=C1")
    refute has_element?(view, ".doing a")
  end

  test "opens a run of another conversation from the agent's runs", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")

    view
    |> element(~s(td.lead a[href="/ops/agents/triage?conversation=C1&run=r2&tab=runs"]))
    |> render_click()

    asked = %{"agent" => "triage", "conversation" => "C1", "through" => "run-r2", "limit" => 1}
    assert {"agent.timeline", asked} in Server.list_asks()

    assert {"agent.events", %{"agent" => "triage", "conversation" => "C1", "after" => "c1"}} in Server.list_streams()
  end

  test "charts the last 30 days of runs", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")
    assert has_element?(view, "#trend svg[aria-label='Runs per day']")
    assert has_element?(view, "#trend", "in the last 7 days")
  end

  test "opens a run's steps from the runs", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage")

    html =
      view
      |> element(~s(td.lead a[href*="run=r1"]))
      |> render_click()

    assert_patch(view, "/ops/agents/triage?run=r1&tab=runs")
    assert html =~ "Filed the flaky test."

    {:ok, _view, html} = live(conn, "/ops/agents/triage?tab=runs&run=gone")
    assert html =~ "This run is no longer in the conversation."
  end

  test "shows an agent's runs, running calls and events", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/ops/agents/triage?tab=runs")
    assert html =~ "The model timed out."
    assert html =~ "1.2M"

    {:ok, _view, html} = live(conn, "/ops/agents/triage?tab=calls")
    assert html =~ "github__search"

    {:ok, view, html} = live(conn, "/ops/agents/triage?tab=events")
    assert html =~ "run.started"
    assert html =~ "Calling github__search"
    assert render(view) =~ "triage"
  end

  test "approves from the approvals page", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/approvals")

    assert html =~ "asked by ana"
    assert has_element?(view, ~s(.waiting-call header a[title="triage"]), "Triage desk")
    assert has_element?(view, ~s(a[href="/ops/agents/triage?run=r1&tab=runs"]), "See its run")

    view
    |> form(".waiting-call form", %{"note" => ""})
    |> render_submit()

    assert {"agent.approve", %{"agent" => "triage", "interrupt" => "toolu_1"}} in Server.list_asks()
    assert render(view) =~ "Approved."
  end

  test "lists the calls an agent waits on, on its page, and approves one", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=waiting")

    assert has_element?(view, ".waiting-call", "Open an issue?")
    assert has_element?(view, ".waiting-call", "Main conversation")
    assert has_element?(view, ~s(.waiting-call a[href="/ops/agents/triage?run=r1&tab=runs"]))

    view
    |> form(".waiting-call form", %{"note" => "Go"})
    |> render_submit()

    assert {"agent.approve", %{"agent" => "triage", "interrupt" => "toolu_1", "note" => "Go"}} in Server.list_asks()

    {:ok, _view, html} = live(conn, "/ops/agents/digest?tab=waiting")
    assert html =~ "Nothing waits on a person."
  end

  test "shows tool and delegate steps, and drafts while a reply streams", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/triage?tab=timeline")
    assert html =~ "Rate limited."
    assert html =~ "Found two reports."

    delta = %{
      "id" => "d1",
      "type" => "wardrik.message.delta",
      "data" => %{"message" => %{"id" => "m9"}, "delta" => "Draft"}
    }

    send(view.pid, {WardrikWeb.Follow, {:event, delta, nil}})

    send(
      view.pid,
      {WardrikWeb.Follow, {:event, %{delta | "data" => %{delta["data"] | "delta" => "ing"}}, nil}}
    )

    send(view.pid, {WardrikWeb.Timeline, :draw})
    render(view)
    assert render(view) =~ "Drafting"

    done = %{
      "id" => "d2",
      "type" => "wardrik.message.completed",
      "data" => %{"message" => %{"id" => "m9"}}
    }

    send(view.pid, {WardrikWeb.Follow, {:event, done, nil}})
    send(view.pid, {WardrikWeb.Follow, :reload})
    render(view)
    refute render(view) =~ "Drafting"
  end

  test "sends an unknown operation back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/ops/operations"}}} =
             live(conn, "/ops/operations/nope")
  end

  test "shows each node's resource use and the agents that use the most memory", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/nodes")
    assert html =~ "Scheduler use"
    assert html =~ "12%"
    assert html =~ "94 MB"
    assert html =~ "Agents by memory"
    assert html =~ "Disk /"
    assert html =~ "Disk /data"
    refute html =~ "Disk /dev/shm"
    assert html =~ "BEAM memory"
    assert html =~ "156 MB in the OS"
    assert html =~ "Persistent terms"
    assert html =~ "Other"
    assert html =~ "What runs on this node"
    assert html =~ "thousand_island"
    assert html =~ "WardrikCore.Agent"
    assert html =~ "No application"
    assert html =~ "data-tip="
    assert has_element?(view, ~s(td a[title="triage"]), "Triage desk")

    send(view.pid, :refresh)
    html = render(view)
    assert html =~ "Work per second"
    assert has_element?(view, ~s([id="cpu-wardrik@box1"] svg path.line))
    assert has_element?(view, ~s([id="memory-wardrik@box1"] td), "94 MB")
  end

  test "shows a running agent's memory and mailbox", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/agents/triage")
    assert html =~ "1.8 MB"
    send(view.pid, :refresh)
    assert render(view) =~ "0/s"
  end

  test "links to the documentation", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/ops")
    assert html =~ ~s(href="https://wardrik.tech")
  end
end
