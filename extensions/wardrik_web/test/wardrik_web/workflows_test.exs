defmodule WardrikWeb.WorkflowsTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    Server.put_assistant_items([])
    on_exit(fn -> Server.put_assistant_items([]) end)
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  defp find_ask(id) do
    Server.list_asks()
    |> Enum.filter(&(elem(&1, 0) == id))
    |> List.last()
  end

  defp await_feed(view) do
    case :sys.get_state(view.pid).socket.assigns.feed do
      {_id, feed} -> await_down(feed)
      nil -> :ok
    end
  end

  defp await_down(feed) do
    ref = Process.monitor(feed)
    assert_receive {:DOWN, ^ref, :process, ^feed, _reason}
  end

  defp change(view, params) do
    view
    |> form("#workflow-form", params)
    |> render_change()
  end

  test "lists an owner's workflows with the configuration's", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/workflows")

    assert html =~ "fix-issue"
    assert html =~ "nightly"
    assert has_element?(view, "#workflow-rows-deployment tr", "config")
    assert has_element?(view, "#workflow-rows-deployment tr", "webhook")
    assert has_element?(view, "#workflow-rows-org-acme tr", "test")
    refute has_element?(view, "#workflow-form")
    assert has_element?(view, "a.nav:not(.off)", "Workflows")
  end

  test "opens a workflow as YAML, checks edits and saves them", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue")

    assert html =~ "on:\n  workflow_dispatch:"
    assert html =~ "jobs:\n  test:\n"
    assert has_element?(view, "button[type=submit]", "Save")

    assert change(view, %{"yaml" => "jobs: [", "name" => "fix-issue"}) =~
             "This isn&#39;t valid YAML."

    assert change(view, %{"yaml" => "jobs: x", "name" => "fix-issue"}) =~ "jobs is a map."
    assert change(view, %{"yaml" => "jobs: {}", "name" => ""}) =~ "Give the workflow a name."

    yaml = "jobs:\n  hello:\n    steps:\n      - agent: assistant\n        prompt: Hi\n"

    view
    |> form("#workflow-form", %{"yaml" => yaml, "name" => "hello"})
    |> render_submit()

    assert_patch(view, "/ops/workflows?owner=acme&workflow=hello")

    assert {"workflows.put", %{"owner" => "acme", "name" => "hello", "workflow" => workflow}} =
             find_ask("workflows.put")

    assert workflow == %{
             "jobs" => %{"hello" => %{"steps" => [%{"agent" => "assistant", "prompt" => "Hi"}]}}
           }
  end

  test "shows a workflow's jobs as a graph before any run, and its webhook's URL", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue")

    assert has_element?(view, "#workflow-summary header", "on: workflow_dispatch")
    assert has_element?(view, "#workflow-summary .run-node.plan", "test")
    refute has_element?(view, "#workflow-hook")

    {:ok, view, _html} = live(conn, "/ops/workflows?owner=deployment&workflow=nightly")
    url = "https://agents.acme.example/v1/owners/deployment/workflows/nightly/hook"

    assert has_element?(view, "#workflow-summary header", "on: webhook")
    assert has_element?(view, "#workflow-hook code", url)
    assert has_element?(view, "#workflow-hook button[data-copy='#{url}']", "Copy")
  end

  test "opens a workflow from a daemon of the previous release without its graph or secrets", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=deployment&workflow=older")

    assert has_element?(view, "#workflow-summary header", "on: workflow_dispatch")
    refute has_element?(view, "#plan-graph")
    refute has_element?(view, "#workflow-secrets")
    assert has_element?(view, "#workflow-runs a", "wfr_older")

    {:ok, view, _html} =
      live(conn, "/ops/workflows?owner=deployment&workflow=older&run=wfr_older")

    assert has_element?(view, "#run-title", "wfr_older")
    assert has_element?(view, "#run-job-list", "Build the app")
  end

  test "lists every owner's workflows in sections, and saves a new one for the owner chosen", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/workflows")

    assert has_element?(view, "#workflows-org-acme summary", "Everyone in acme")
    assert has_element?(view, "#workflows-org-acme a", "fix-issue")
    assert has_element?(view, "#workflows-deployment a", "nightly")
    refute has_element?(view, "#workflows-org-acme a", "nightly")

    view
    |> element("a", "New workflow")
    |> render_click()

    refute has_element?(view, "#workflow-list")

    view
    |> form("#workflow-form", %{"name" => "digest", "owner" => "deployment"})
    |> render_submit()

    assert {"workflows.put", %{"owner" => "deployment", "name" => "digest"}} =
             find_ask("workflows.put")
  end

  test "says who owns a workflow, whom its runs act for, and which secrets are missing", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue")

    assert has_element?(view, "#workflow-facts", "acme. Everyone in acme.")
    assert has_element?(view, "#workflow-facts", "The person who starts each run.")
    assert has_element?(view, "#secret-HOOK_SECRET .pill", "found")
    assert has_element?(view, "#secret-HOOK_SECRET", "Signs the webhook's requests.")
    assert has_element?(view, "#secret-GITHUB_TOKEN .pill", "missing")

    assert has_element?(
             view,
             "#secret-GITHUB_TOKEN",
             "Missing for Me. It's saved under acme. Add it under Me."
           )
  end

  test "runs a workflow with its inputs, then follows the run", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue")

    assert html =~ "The issue to fix."
    assert has_element?(view, "select[name='inputs[level]'] option[selected]", "low")
    assert has_element?(view, "#workflow-summary ~ #workflow-runs ~ #workflow-form")
    assert has_element?(view, "#workflow-run-rows tr", "Fix issue 42")
    assert has_element?(view, "#workflow-run-rows .pill", "failure")

    view
    |> form("#workflow-run", %{"inputs" => %{"issue" => "42", "level" => "high"}})
    |> render_submit()

    assert {"workflows.run", %{"inputs" => inputs}} = find_ask("workflows.run")
    assert inputs == %{"issue" => "42", "level" => "high", "dry" => false}
    assert_patch(view, "/ops/workflows?owner=acme&run=wfr_new&workflow=fix-issue")
    assert has_element?(view, "#workflow-run-detail button", "Cancel")

    view
    |> element("#workflow-run-detail button", "Cancel")
    |> render_click()

    assert {"workflow_runs.cancel", %{"run" => "wfr_new"}} = find_ask("workflow_runs.cancel")
    assert has_element?(view, "#workflow-run-detail .pill", "cancelled")
  end

  test "shows a run on a page of its own, titled with the run's title", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue&run=wfr_1")

    assert has_element?(view, "#run-title", "Fix issue 42")
    assert has_element?(view, "#run-summary", "Started by")
    assert has_element?(view, "#run-summary code", "wfr_1")
    refute has_element?(view, "#workflow-form")
    refute has_element?(view, "#workflow-run")

    view
    |> element("#run-back")
    |> render_click()

    assert_patch(view, "/ops/workflows?owner=acme&workflow=fix-issue")
    assert has_element?(view, "#workflow-form")
    refute has_element?(view, "#run-title")

    view
    |> element("#workflow-back")
    |> render_click()

    assert_patch(view, "/ops/workflows?owner=acme")
    assert has_element?(view, "#workflow-list a", "fix-issue")
  end

  test "shows a failed run's jobs and logs, runs failed jobs again, and tells the assistant", %{
    conn: conn
  } do
    {:ok, view, html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue&run=wfr_1")

    assert html =~ "1 test, 1 failure"
    assert html =~ "attempt 2"

    view
    |> element("#page-chat-open")
    |> render_click()

    assert has_element?(view, "#page-chat-prompts .prompt", "Why did this run fail?")

    view
    |> element(".prompt", "Why did this run fail?")
    |> render_click()

    render_async(view)
    assert {"agent.ask", %{"context" => context}} = find_ask("agent.ask")
    assert context =~ "The person has the workflow fix-issue open, to save as fix-issue."
    assert context =~ "```yaml\n"
    assert context =~ "The person has the run wfr_1 open. It is failure."
    assert context =~ "- test: failure The step step-1 failed. Its log ends:\n1 test, 1 failure"
    assert context =~ "call workflows_put with the owner acme"

    view
    |> element("#workflow-run-detail button", "Run failed jobs again")
    |> render_click()

    assert {"workflow_runs.rerun", %{"owner" => "acme", "run" => "wfr_1"}} =
             find_ask("workflow_runs.rerun")
  end

  test "follows the open run's changes as they stream in", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue&run=wfr_live")

    await_feed(view)
    assert render(view) =~ "success"
    assert has_element?(view, "#run-summary .pill", "success")
    assert has_element?(view, ".run-node.success", "test")

    assert {"workflow_runs.get", %{"owner" => "acme", "run" => "wfr_live"}} in Server.list_streams()
  end

  test "draws the run's jobs as a graph, and shows the steps of the job pressed", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue&run=wfr_1")

    assert has_element?(view, ".run-node.open", "test")
    assert has_element?(view, ".run-node", "Build the app")
    assert has_element?(view, ".run-node", "1m 05s")
    assert has_element?(view, ".run-node", "12s")
    assert has_element?(view, ".run-graph .edge")
    assert has_element?(view, ".run-graph .send-back", "sent back: run 2 of 3")
    refute has_element?(view, ".run-job pre", "built")

    view
    |> element(".run-node", "Build the app")
    |> render_click()

    assert has_element?(view, ".run-node.open", "Build the app")
    assert has_element?(view, ".run-job pre", "built")
    refute has_element?(view, ".run-job pre", "1 test, 1 failure")
  end

  test "lists the run's jobs beside the graph, and opens the job pressed in the list", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue&run=wfr_1")

    assert has_element?(view, "#run-graph[phx-hook=Zoom] .graph-tools [data-zoom=fit]")
    assert has_element?(view, "#run-job-list .run-job-link.on", "test")

    view
    |> element("#run-job-list .run-job-link", "Build the app")
    |> render_click()

    assert has_element?(view, "#run-job-list .run-job-link.on", "Build the app")
    assert has_element?(view, ".run-node.open", "Build the app")
    assert has_element?(view, ".run-job pre", "built")
  end

  test "shows how the workflow's last runs went, under the graph and on each box", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue&run=wfr_1")

    assert has_element?(view, "#workflow-stats header", "The last 4 runs")
    assert has_element?(view, "#workflow-stats header", "75% succeeded, median 1m 5s")
    assert has_element?(view, "#workflow-stats-0 tr:first-child", "Whole job")
    assert has_element?(view, "#workflow-stats tr", "12.0s")
    assert has_element?(view, "#workflow-stats tr", "30.0s")
    assert has_element?(view, "#workflow-stats tr", "Review the change")
    assert has_element?(view, "#workflow-stats tr", "10.5k")
    assert has_element?(view, "#workflow-stats tr", "$0.02")
    assert has_element?(view, ".run-node .usual", "median 12.0s, 75%")
    assert has_element?(view, ".run-job summary .sub", "4.2s, 1.5k tokens, $0.0040")
  end

  test "shows the assistant's workflow in the editor, and Save lets its call go ahead", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&new=1")

    view
    |> element("#page-chat-open")
    |> render_click()

    arguments = %{
      "owner" => "acme",
      "name" => "triage",
      "workflow" => %{
        "jobs" => %{"read" => %{"steps" => [%{"agent" => "triager", "prompt" => "Read it."}]}}
      }
    }

    step = %{
      "id" => "tool-call_9",
      "type" => "tool",
      "name" => "workflows_put",
      "status" => "running",
      "arguments" => arguments
    }

    run = %{
      "id" => "run-r9",
      "kind" => "run",
      "status" => "waiting",
      "steps" => [step],
      "interrupts" => [%{"id" => "int_9", "tool_call_id" => "call_9"}]
    }

    Server.put_assistant_items([run])
    send(view.pid, {WardrikWeb.Follow, :reload})

    assert has_element?(view, "#workflow-form[data-call=waiting]")

    assert has_element?(
             view,
             "#workflow-call",
             "Press Save to let the assistant save the workflow."
           )

    assert has_element?(view, "input[name=name][value=triage]")
    assert render(view) =~ "prompt: Read it."

    view
    |> form("#workflow-form")
    |> render_submit()

    render_async(view)
    assert {"agent.approve", %{"interrupt" => "int_9"}} = find_ask("agent.approve")
  end

  test "removes a saved workflow, and offers no Remove for the configuration's", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=deployment&workflow=nightly")
    refute has_element?(view, "button", "Remove")
    assert has_element?(view, "button[type=submit]", "Save as nightly-2")

    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&workflow=fix-issue")

    view
    |> element("button", "Remove")
    |> render_click()

    assert_patch(view, "/ops/workflows?owner=acme")
    assert {"workflows.remove", %{"owner" => "acme", "name" => "fix-issue"}} in Server.list_asks()
  end

  test "Discard turns the assistant's workflow down, and the person's own edit replaces it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/workflows?owner=acme&new=1")

    view
    |> element("#page-chat-open")
    |> render_click()

    show_waiting(view)
    Server.put_assistant_items([])

    view
    |> element("#workflow-call button", "Discard")
    |> render_click()

    render_async(view)
    assert {"agent.deny", %{"interrupt" => "int_9", "reason" => reason}} = find_ask("agent.deny")
    assert reason =~ "discarded"
    refute has_element?(view, "#workflow-call")

    view
    |> element("#page-chat button", "New chat")
    |> render_click()

    show_waiting(view)

    view
    |> form("#workflow-form", %{"yaml" => "jobs: {}", "name" => "mine"})
    |> render_submit()

    render_async(view)
    assert {"agent.deny", %{"reason" => reason}} = find_ask("agent.deny")
    assert reason =~ "saved their own version"
    assert {"workflows.put", %{"name" => "mine"}} = find_ask("workflows.put")
  end

  defp show_waiting(view) do
    arguments = %{"owner" => "acme", "name" => "triage", "workflow" => %{"jobs" => %{}}}

    step = %{
      "id" => "tool-call_9",
      "type" => "tool",
      "name" => "workflows_put",
      "status" => "running",
      "arguments" => arguments
    }

    run = %{
      "id" => "run-r9",
      "kind" => "run",
      "status" => "waiting",
      "steps" => [step],
      "interrupts" => [%{"id" => "int_9", "tool_call_id" => "call_9"}]
    }

    Server.put_assistant_items([run])
    send(view.pid, {WardrikWeb.Follow, :reload})
    render(view)
  end
end
