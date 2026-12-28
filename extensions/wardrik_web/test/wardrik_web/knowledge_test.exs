defmodule WardrikWeb.KnowledgeTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  test "shows and edits the files of the owner a person picks", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/knowledge")
    assert html =~ "AGENTS.md"

    assert has_element?(view, "#knowledge-section-org-acme .owner-heading", "Everyone in acme")

    view
    |> element("#knowledge-section-org-globex a.owner-toggle")
    |> render_click()

    html =
      view
      |> element(".file-list a", "AGENTS.md")
      |> render_click()

    assert html =~ "Conventions of globex"

    view
    |> element(".files button", "Edit")
    |> render_click()

    view
    |> form("#file-form", %{"content" => "Say please."})
    |> render_submit()

    assert [%{"owner" => "globex", "path" => "AGENTS.md", "content" => "Say please."}] =
             for({"knowledge.put", input} <- Server.list_asks(), do: input)
  end
end
