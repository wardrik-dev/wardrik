defmodule WardrikWeb.PauseTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Follow
  alias WardrikWeb.Pause
  alias WardrikWeb.Test.Server

  @endpoint WardrikWeb.Test.Endpoint
  @chat "/projects/acme/ops/chat/triage"

  setup do
    conn = Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})
    %{conn: conn}
  end

  defp count_asks, do: length(Server.list_asks())

  defp pause(view) do
    send(view.pid, {Pause, :pause})
    render(view)
  end

  test "fills the path's parameters in the links, and shows the host's sidebar", %{conn: conn} do
    {:ok, view, html} = live(conn, @chat)
    assert html =~ "Project of ana"
    assert has_element?(view, "#wardrik-nav .foot", "Signed in as ana")
    refute html =~ "Documentation"
    refute html =~ "operators"
    assert has_element?(view, ~s(a.nav[href="/projects/acme/ops/chat/digest"]))
  end

  test "shows the host's list of pages in place of its own", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/acme/ops/audit")
    assert has_element?(view, "#wardrik-nav .pages .here", "/projects/acme/ops/audit")
    refute has_element?(view, "#wardrik-nav .pages a.nav")
    refute has_element?(view, "#wardrik-nav .own-chats")
    assert has_element?(view, ".topbar .topbar-end .bell", "Notifications for /projects/acme/ops")
  end

  test "gives the host's list the chats, and keeps them current", %{conn: conn} do
    {:ok, view, _html} = live(conn, @chat)
    assert has_element?(view, ".own-chats a.thread")

    view
    |> element(".own-chats #chat-search")
    |> render_change(%{"search" => "nothing"})

    refute has_element?(view, ".own-chats a.thread")
    assert has_element?(view, ".own-chats .none", "No chat matches.")
  end

  test "a paused page asks the server for nothing", %{conn: conn} do
    {:ok, view, _html} = live(conn, @chat)
    assert pause(view) =~ "Updates are paused"
    asked = count_asks()

    send(view.pid, :refresh)
    send(view.pid, {Follow, :retry})
    send(view.pid, {Follow, :reload})
    render(view)
    assert count_asks() == asked
  end

  test "a paused page resumes when the person returns, and reads its data again", %{conn: conn} do
    {:ok, view, _html} = live(conn, @chat)
    pause(view)
    asked = count_asks()

    refute render_hook(view, Pause.resume_event()) =~ "Updates are paused"
    render(view)
    assert count_asks() > asked
  end

  test "a page without a pause time never pauses", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops")
    refute html =~ "phx-window-focus"
    refute render(view) =~ "Updates are paused"
  end

  test "a lost stream starts again from a fresh page", %{conn: conn} do
    {:ok, view, _html} = live(conn, @chat)
    send(view.pid, {Follow, {:lost, "The event stream closed."}})
    assert render(view) =~ "The event stream closed."

    send(view.pid, {Follow, :retry})
    render(view)

    streams = Server.list_streams()
    assert {"agent.timeline", %{"agent" => "triage", "limit" => _limit}} = List.last(streams)
  end
end
