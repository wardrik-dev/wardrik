defmodule WardrikWeb.DeploymentTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint

  defp sign_in(user), do: Plug.Test.init_test_session(build_conn(), %{"user" => user})

  defp find_saved_secret(name),
    do: Enum.find(Server.list_asks(), &match?({"secrets.put", %{"name" => ^name}}, &1))

  test "shows the Health and Settings pages only where the host turns them on" do
    {:ok, view, _html} = live(sign_in("ana"), "/ops")
    assert has_element?(view, "a.nav[href='/ops/health']", "Health")
    assert has_element?(view, "a.nav[href='/ops/settings']", "Settings")

    {:ok, view, _html} = live(sign_in("ana"), "/projects/one/ops")
    refute has_element?(view, "a.nav", "Health")
  end

  test "shows the checks that failed first, and saves a missing secret" do
    {:ok, view, html} = live(sign_in("ana"), "/ops/health")
    assert html =~ "Checking…"
    assert render_async(view) =~ "1 check failed"
    assert has_element?(view, "tbody tr:first-child", "mcp notes")
    assert has_element?(view, "#secret-BRAVE_API_KEY", "agent finder's web_search")

    html =
      view
      |> form("#secret-BRAVE_API_KEY", %{"value" => "s3cret"})
      |> render_submit()

    assert html =~ "Saved BRAVE_API_KEY."
    assert html =~ "Restart it to use BRAVE_API_KEY"
    refute html =~ "s3cret"

    assert {"secrets.put", %{"purpose" => "api_key", "value" => "s3cret"}} =
             find_saved_secret("BRAVE_API_KEY")
  end

  test "saves the settings, and keeps those of config.yaml read-only" do
    {:ok, view, html} = live(sign_in("ana"), "/ops/settings")
    assert html =~ "Set in configuration"
    assert html =~ "local:small"
    assert html =~ "servers/*, assistant"
    refute has_element?(view, "input[name='input[max_per_node]']")
    assert has_element?(view, "input[name='input[retention]'][value='7']")

    assert render_submit(view, "save", %{"input" => %{"retention" => "0"}}) =~
             "Keep events for a day or more."

    limits = %{"0" => %{"provider" => "anthropic", "requests_per_minute" => "50"}}
    input = %{"retention" => "9", "limits" => limits}
    assert render_submit(view, "save", %{"input" => input}) =~ "is applying the new settings"
    assert_patch(view, "/ops/settings?saved=true")
    assert has_element?(view, "input[name='input[retention]'][value='9']")
    assert has_element?(view, "input[value='anthropic']")
    assert render_click(view, "reload", %{}) =~ "Read the files again"

    assert render_submit(view, "save", %{"input" => input}) =~ "Nothing changed"
    assert render_submit(view, "save", %{"input" => %{"retention" => "x"}}) =~ "retention"

    render_click(view, "form-add", %{"path" => ~s(["limits"])})
    refute render_change(view, "change", %{"input" => %{}}) =~ "Nothing changed"
  end

  test "shows why a person can't open the pages" do
    {:ok, view, _html} = live(sign_in("stranger"), "/ops/health")
    assert render_async(view) =~ "Not yours."

    {:ok, view, html} = live(sign_in("stranger"), "/ops/settings")
    assert html =~ "Not yours."
    refute has_element?(view, "#settings-form")
  end
end
