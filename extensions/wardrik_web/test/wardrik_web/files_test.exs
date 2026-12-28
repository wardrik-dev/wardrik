defmodule WardrikWeb.FilesTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint
  @files "/ops/agents/triage?tab=files"
  @launch "/ops/agents/triage?file=notes%2Flaunch.md&tab=files"

  setup do
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  defp list_puts, do: for({"agent.file_put", input} <- Server.list_asks(), do: input)

  defp click(view, text) do
    view
    |> element(".files button", text)
    |> render_click()
  end

  defp save(view, input) do
    view
    |> form("#file-form", input)
    |> render_submit()
  end

  defp upload(view, name, content) do
    files = file_input(view, "#upload-form", :files, [%{name: name, content: content}])

    view
    |> form("#upload-form")
    |> render_change(files)

    render_upload(files, name)

    render(view)
  end

  test "shows a Markdown file as a page", %{conn: conn} do
    {:ok, view, _html} = live(conn, @files)

    html =
      view
      |> element(".file-list a", "notes/launch.md")
      |> render_click()

    assert html =~ "<h1>Launch</h1>"
    assert html =~ "kind: plan"
    assert html =~ "checkbox"
    assert html =~ ~s(href="https://wardrik.tech")
    refute html =~ "<script>alert"
    assert has_element?(view, ".document a[href*='file=log.txt']", "the log")
  end

  test "lists AGENTS.md first, then the most recently written files", %{conn: conn} do
    {:ok, view, _html} = live(conn, @files)

    paths =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".file-list a code")
      |> Enum.map(&LazyHTML.text/1)

    assert paths == ["AGENTS.md", "log.txt", "data.json", "notes/launch.md"]
  end

  test "shows other files as text", %{conn: conn} do
    {:ok, view, _html} = live(conn, @files <> "&file=log.txt")
    assert has_element?(view, "pre.plain-text", "# not a heading")

    {:ok, view, _html} = live(conn, @files <> "&file=data.json")
    assert has_element?(view, "code.language-json")
  end

  test "says when a file is gone", %{conn: conn} do
    {:ok, _view, html} = live(conn, @files <> "&file=gone.md")
    assert html =~ "triage has no file gone.md."
  end

  test "saves over the version that was opened", %{conn: conn} do
    {:ok, view, _html} = live(conn, @launch)
    click(view, "Edit")
    assert save(view, %{"content" => "# New"}) =~ "<h1>Launch</h1>"

    puts = list_puts()

    assert %{"path" => "notes/launch.md", "content" => "# New", "version" => "v1"} =
             List.last(puts)
  end

  test "keeps what was typed when the file changed meanwhile", %{conn: conn} do
    {:ok, view, _html} = live(conn, @launch)
    click(view, "Edit")

    assert save(view, %{"content" => "late"}) =~
             "This file changed while you were editing it"

    assert has_element?(view, "textarea", "late")

    assert click(view, "Open the latest") =~ "<h1>Launch</h1>"
  end

  test "creates a file, and never over another", %{conn: conn} do
    {:ok, view, _html} = live(conn, @files)
    click(view, "New")

    assert save(view, %{"path" => "log.txt", "content" => "x"}) =~
             "already a file at log.txt."

    save(view, %{"path" => "new.md", "content" => "x"})
    assert_patch(view, "/ops/agents/triage?file=new.md&tab=files")

    puts = list_puts()
    put = List.last(puts)
    assert %{"path" => "new.md", "content" => "x"} = put
    refute Map.has_key?(put, "version")
  end

  test "uploads text files only, and never over another", %{conn: conn} do
    {:ok, view, _html} = live(conn, @files)

    assert upload(view, "brief.md", "# Brief") =~ "Uploaded brief.md."
    puts = list_puts()
    assert %{"path" => "brief.md", "content" => "# Brief"} = List.last(puts)

    assert upload(view, "log.txt", "x") =~ "already a file at log.txt."

    html = upload(view, "logo.png", <<137, 80, 255>>)
    assert html =~ "logo.png isn&#39;t a text file."
    refute html =~ "already a file at log.txt."
  end

  test "deletes a file", %{conn: conn} do
    {:ok, view, _html} = live(conn, @launch)
    click(view, "Delete")
    assert_patch(view, "/ops/agents/triage?tab=files")

    asks = Server.list_asks()
    assert {"agent.file_delete", %{"path" => "notes/launch.md", "agent" => "triage"}} in asks
  end

  test "searches files", %{conn: conn} do
    {:ok, view, _html} = live(conn, @files)
    search = form(view, "#file-search", %{"query" => "launch"})

    assert render_change(search) =~ "Posted the launch."
    refute has_element?(view, ".file-list", "data.json")

    assert view
           |> form("#file-search", %{"query" => "nothing"})
           |> render_change() =~ "No file matches."

    assert view
           |> form("#file-search", %{"query" => ""})
           |> render_change() =~ "data.json"
  end
end
