defmodule WardrikWeb.PoliciesTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  test "lists an owner's policies with the configuration's, and who uses each", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/policies")

    assert html =~ "coding"
    assert html =~ ~s(<span class="sub">config</span>)
    assert html =~ "Used by Triage desk"
    assert html =~ "Choose a policy to read or edit it"
    assert has_element?(view, "a.nav:not(.off)", "Policies")
  end

  test "opens a policy as YAML in policy-file order, and saves an edited copy", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/policies?owner=deployment&policy=careful")

    assert html =~ "ask:\n  echo: Echo?\ndeny:\n  - shell/*\n"
    assert has_element?(view, "input[name=name][value=careful-2]")
    assert has_element?(view, "button[type=submit]", "Save as careful-2")
    assert has_element?(view, "a[href='/ops/agents/triage']", "Triage desk")

    assert change(view, %{"name" => "careful"}) =~ "careful comes from the configuration."

    assert change(view, %{"yaml" => "ask: [", "name" => "x"}) =~ "This isn&#39;t valid YAML."
    assert_push_event(view, "yaml-problem", %{})

    assert change(view, %{"yaml" => "allow:\n  - a\n b: c\n", "name" => "x"}) =~
             "This isn&#39;t valid YAML at line 3, column 2."

    assert_push_event(view, "yaml-problem", %{line: 3, column: 2})
    assert change(view, %{"yaml" => "ask: echo", "name" => "x"}) =~ "ask takes a list"
    assert_push_event(view, "yaml-problem", %{})

    view
    |> form("#policy-form", %{
      "yaml" => "deny: [echo]\n",
      "name" => "careful-2",
      "owner" => "acme"
    })
    |> render_submit()

    assert_patch(view, "/ops/policies?owner=acme&policy=careful-2")

    asks = Enum.reverse(Server.list_asks())
    assert {"policies.put", put} = List.keyfind(asks, "policies.put", 0)

    assert put == %{"owner" => "acme", "name" => "careful-2", "policy" => %{"deny" => ["echo"]}}
  end

  test "starts a new policy, and removes a saved one", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/policies?owner=acme&new=1")
    assert render(view) =~ "Give the policy a name."

    {:ok, view, _html} = live(conn, "/ops/policies?owner=acme&policy=coding")
    assert has_element?(view, "button[type=submit]", "Save")

    view
    |> element("button", "Remove")
    |> render_click()

    assert_patch(view, "/ops/policies?owner=acme")
    assert {"policies.remove", %{"owner" => "acme", "name" => "coding"}} in Server.list_asks()
  end

  defp change(view, params) do
    view
    |> form("#policy-form", params)
    |> render_change()
  end
end
