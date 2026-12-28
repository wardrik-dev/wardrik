defmodule WardrikWeb.SettingsTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Connections
  alias WardrikWeb.Test.Servers

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    Servers.reset()
    Connections.reset()
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  test "lists the settings pages, and marks the ones that are off", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops")

    assert has_element?(view, "a.nav:not(.off)", "MCP servers")
    assert has_element?(view, "a.nav.off", "Notify targets")
    assert has_element?(view, "a.nav.off", "OAuth apps")

    {:ok, _view, html} = live(conn, "/ops/notify")
    assert html =~ "This page is off"
    assert html =~ "WardrikWeb.Settings"
    assert html =~ "notify_targets: {MyApp.WardrikNotifyTargets, []}"

    {:ok, _view, html} = live(conn, "/ops/oauth")
    assert html =~ "This page is off"
  end

  test "lists every owner's servers in sections, with the ones it can't change", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/servers")

    assert html =~ "MCP servers"
    assert html =~ "a b"
    assert html =~ "Set in configuration"
    refute has_element?(view, "#owner-picker")

    assert has_element?(view, "#servers-me summary", "Only you")
    assert has_element?(view, "#servers-me .section-count", "0")
    assert has_element?(view, "#servers-me .section-empty", "None yet.")
    assert has_element?(view, "#servers-org-acme summary", "Everyone in acme")
    assert has_element?(view, "#servers-org-acme td", "https://crm.test/mcp")
    assert has_element?(view, "#servers-deployment summary", "Every agent in this")
    assert has_element?(view, "#servers-deployment code", "search")
    refute has_element?(view, "#servers-org-acme code", "search")

    assert has_element?(view, "button[phx-click=remove][phx-value-name=crm]")
    assert has_element?(view, "button[phx-click=open][phx-value-name=crm]", "Edit")
    assert has_element?(view, "button[phx-click=open][phx-value-name=github]", "View")
    refute has_element?(view, "button[phx-click=remove][phx-value-name=github]")
    assert has_element?(view, "input[type=password][name='input[token]']")
    assert has_element?(view, "#f-setting-owner option[selected][value=ana]", "Me")
  end

  test "adds and removes a server", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/servers")

    view
    |> form("#settings-form", %{"name" => ""})
    |> render_change()

    html =
      view
      |> form("#settings-form", %{"name" => ""})
      |> render_submit()

    assert html =~ "Fill in the server&#39;s required fields."

    html =
      view
      |> form("#settings-form", %{"name" => "bad"})
      |> render_submit()

    assert html =~ "That name is taken."

    html =
      view
      |> form("#settings-form", %{"name" => "jira", "input" => %{"url" => "https://jira.test"}})
      |> render_submit()

    assert html =~ "Saved jira."
    refute html =~ "That name is taken."
    assert has_element?(view, "#servers-me td", "https://jira.test")

    html =
      view
      |> element("button", "Done")
      |> render_click()

    refute html =~ ~s("owner": "acme")

    html =
      view
      |> element("button[phx-click=remove][phx-value-name=jira]")
      |> render_click()

    assert html =~ "Removed jira."
    refute render(view) =~ "jira.test"

    view
    |> form("#settings-form", %{"name" => "wiki", "owner" => "acme"})
    |> render_submit()

    assert has_element?(view, "#servers-org-acme code", "wiki")
  end

  test "fills the form from a starter, and tests what it saves", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/servers")

    refute has_element?(view, "button[phx-click=start]:not([phx-value-name=tracker])")

    view
    |> element("button[phx-click=start][phx-value-name=tracker]")
    |> render_click()

    assert has_element?(view, "#f-setting-name[value=tracker]")
    assert has_element?(view, "input[name='input[url]'][value='https://tracker.test/mcp']")

    html =
      view
      |> form("#settings-form")
      |> render_submit()

    assert html =~ "Saved tracker."
    assert render_async(view) =~ "tracker answers."

    view
    |> element("button[phx-click=test][phx-value-name=search]")
    |> render_click()

    assert render_async(view) =~ "search: search didn&#39;t answer."
    assert has_element?(view, "button[phx-click=test][phx-value-name=crm]:not([disabled])")
  end

  test "changes a server in place, and copies one it can't change", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/servers")

    view
    |> element("button[phx-click=open][phx-value-name=crm]")
    |> render_click()

    assert has_element?(view, "#f-setting-name[readonly][value=crm]")
    assert has_element?(view, "input[name='input[url]'][value='https://crm.test/mcp']")

    html =
      view
      |> form("#settings-form", %{"input" => %{"url" => "https://crm.test/v2"}})
      |> render_submit()

    assert html =~ "Saved crm."
    assert html =~ "https://crm.test/v2"
    refute html =~ "https://crm.test/mcp"

    view
    |> element("button[phx-click=open][phx-value-name=github]")
    |> render_click()

    assert has_element?(view, "#settings-form fieldset[disabled]")
    assert render(view) =~ "You can&#39;t change github here."

    view
    |> element("button", "Save as new")
    |> render_click()

    refute has_element?(view, "#settings-form fieldset[disabled]")
    assert has_element?(view, "#f-setting-name[value=github-2]")

    html =
      view
      |> form("#settings-form")
      |> render_submit()

    assert html =~ "Saved github-2."
    assert html =~ "https://gh.test/mcp"
  end

  test "shows the error a source returns", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/servers")

    assert render_click(view, "remove", %{"name" => "github", "owner" => "acme"}) =~
             "It&#39;s in config.yaml."
  end

  test "keeps a secret's value out of the page", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/secrets")
    assert html =~ "&#39;s secrets</p>"

    assert html =~ "API_KEY"
    refute has_element?(view, "#owner-picker")
    refute html =~ "More settings"
    assert has_element?(view, "input[type=password][name='input[value]']")

    html =
      view
      |> form("#settings-form", %{"name" => "TOKEN", "input" => %{"value" => "s3cret"}})
      |> render_submit()

    assert html =~ "Saved TOKEN."
    refute html =~ "s3cret"
  end

  test "connects and disconnects accounts", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/connections")

    assert html =~ "signing in"
    assert html =~ "not connected"

    html =
      view
      |> element("button[phx-value-provider=google]")
      |> render_click()

    assert html =~ "Disconnected google."

    assert render_click(view, "connect", %{"provider" => "google"}) =~
             "google is already connected."

    html =
      view
      |> element("button[phx-value-provider=github]")
      |> render_click()

    assert html =~ "ABCD-1234"
    assert html =~ "https://github.test/device"

    Connections.handle_connect("github")
    send(view.pid, :refresh)
    refute render(view) =~ "ABCD-1234"

    html =
      view
      |> element("button[phx-value-provider=linear]")
      |> render_click()

    assert html =~ "Enter the code here"

    html =
      view
      |> form("#pair-form", %{"code" => "BAD"})
      |> render_submit()

    assert html =~ "Wrong code."

    html =
      view
      |> form("#pair-form", %{"code" => " GOOD "})
      |> render_submit()

    assert html =~ "Connected linear."

    refute has_element?(view, "#signing-in")

    view
    |> element("button[phx-value-provider=slack]", "Connect")
    |> render_click()

    assert render(view) =~ "slack isn&#39;t set up."

    assert render_click(view, "disconnect", %{"provider" => "slack"}) =~
             "Slack can&#39;t be disconnected."

    html =
      view
      |> element("button[phx-value-provider=linear]")
      |> render_click()

    assert html =~ "Disconnected linear."

    view
    |> element("button[phx-value-provider=linear]")
    |> render_click()

    view
    |> element("#signing-in button", "Cancel")
    |> render_click()

    refute has_element?(view, "#signing-in")
  end

  test "shows what an agent gets", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/ops/agents/triage?tab=access")

    assert html =~ "user_42"
    assert html =~ "acme:github"
    assert html =~ "1 tools"
    assert html =~ "no tools now"
    assert html =~ "shell/*"
    assert html =~ "Named policy"
    assert html =~ "Sent by your app"
    assert html =~ "T0123"
    assert html =~ "read only"
    assert html =~ "zai:glm"
  end

  test "links what an agent gets to the pages that manage it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?tab=access")

    assert has_element?(view, ~s(a[href="/ops/servers?owner=acme"]), "github")
    assert has_element?(view, ~s(a[href="/ops/policies?policy=careful"]), "careful")
    assert has_element?(view, ~s(a[href="/ops/knowledge?owner=acme"]), "acme")
    refute has_element?(view, ".card header a", "Manage")

    {:ok, view, _html} = live(conn, "/daemon/agents/triage?tab=access")
    refute has_element?(view, ~s(td a[href^="/daemon/servers"]))
  end

  test "the prices page offers the catalog's models by name, and saves the chosen ID", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/prices")

    assert has_element?(view, "#f-setting-name-picker[phx-hook=ModelPicker]")

    assert has_element?(
             view,
             "#f-setting-name-value option[value='anthropic:claude-haiku-4-5']",
             "Claude Haiku"
           )

    html =
      view
      |> form("#settings-form", name: "anthropic:claude-haiku-4-5", input: %{input: "3"})
      |> render_submit()

    assert html =~ "Saved anthropic:claude-haiku-4-5."

    view
    |> element("button[phx-click=open][phx-value-name='zai:glm-5']")
    |> render_click()

    refute has_element?(view, "#f-setting-name-picker")
    assert has_element?(view, "input#f-setting-name[value='zai:glm-5']")
  end
end
