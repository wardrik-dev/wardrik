defmodule WardrikWeb.ChatTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Drafts
  alias WardrikWeb.Test.Server
  alias WardrikWeb.Timeline

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    %{conn: Plug.Test.init_test_session(build_conn(), %{"user" => "ana"})}
  end

  defp last(id),
    do:
      Enum.reduce(Server.list_asks(), nil, fn {asked, input}, last ->
        if(asked == id, do: input, else: last)
      end)

  test "lists the agents to chat with, under the links to the other pages", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/chat")

    assert html =~ "Pick an agent to chat with."
    assert has_element?(view, ~s(a[href="/ops/chat/triage"]))
    assert has_element?(view, ~s(.side a.nav.on[href="/ops/chat"]), "Chat")
    assert has_element?(view, ~s(.side a.nav[href="/ops"]), "Agents")
    assert has_element?(view, ~s(.side a.nav[href="/ops/approvals"]), "Approvals")

    {:ok, chat, _html} = live(conn, "/ops/chat/triage")
    assert has_element?(chat, ~s(.side a.nav.on[href="/ops/chat/triage"]))
    refute has_element?(chat, ~s(.side a.nav.on[href="/ops/chat"]))
    assert has_element?(chat, ~s(.side a.nav[href="/ops/audit"]), "Audit")

    {:ok, dashboard, _html} = live(conn, "/ops")
    assert has_element?(dashboard, ~s(a.nav[href="/ops/chat"]), "Chat")
    refute has_element?(dashboard, ".side .chats")
  end

  test "chats with an agent: its answers as markdown, approvals, and asking", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/chat/triage")

    assert html =~ "File the flaky test"
    assert html =~ "<h1>Triage desk"
    assert html =~ ~s(placeholder="Message Triage desk")
    assert html =~ "<p>Opening an issue.</p>"
    refute html =~ "zai:glm"
    assert html =~ "Open an issue?"
    assert has_element?(view, ~s(a[href="/ops/agents/triage"]), "Details")

    view
    |> form(".composer", %{"content" => "Any news?"})
    |> render_submit()

    assert %{"agent" => "triage", "content" => "Any news?"} =
             last("agent.ask")

    assert_push_event(view, "composer:sent", %{})

    view
    |> form(".ask form", %{"note" => "ok"})
    |> render_submit()

    assert %{"agent" => "triage", "interrupt" => "toolu_1"} =
             last("agent.approve")
  end

  test "starts a new chat, which reads as empty until its first message", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    view
    |> element(".side .agent.open button.new")
    |> render_click()

    assert {path, _flash} = assert_redirect(view)
    assert %URI{path: "/ops/chat/triage", query: query} = URI.parse(path)
    assert %{"conversation" => "web " <> _stamp = conversation} = URI.decode_query(query)

    {:ok, _chat, html} = live(conn, path)
    refute html =~ "no such"
    assert html =~ conversation
  end

  test "counts the calls waiting for approval in the sidebar and the tab's title", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    assert has_element?(view, ~s(.side a[href="/ops/chat/triage"] .count), "1")
    refute has_element?(view, ~s(.side a[href="/ops/chat/digest"] .count))
    assert page_title(view) =~ "(1) Triage desk"

    # The open chat shows its own call in line, not as a link to elsewhere.
    refute has_element?(view, ".elsewhere a")

    send(view.pid, :refresh)
    assert has_element?(view, ~s(.side a[href="/ops/chat/triage"] .count), "1")
  end

  test "links calls waiting in other chats", %{conn: conn} do
    {:ok, view, _html} =
      live(conn, "/ops/chat/triage?conversation=web%202026-11-16%2010:00:00%20ab")

    assert has_element?(view, ~s(.elsewhere a[href="/ops/chat/triage"]), "github/open_issue")

    assert has_element?(
             view,
             ~s(#waiting-notify[data-text="Triage desk is waiting for your approval."])
           )
  end

  test "says what the agent does while it works, and asks in plain words" do
    html =
      render_component(&Timeline.timeline/1,
        items: [
          {"item-r1",
           %{
             "kind" => "run",
             "status" => "waiting",
             "interrupts" => [
               %{"id" => "c1", "name" => "claude__execute", "arguments" => %{"command" => "ls ~"}}
             ]
           }}
        ],
        chat: true
      )

    assert html =~ "Allow claude/execute?"
    assert html =~ "<dt>command</dt>"
    assert html =~ "<code>ls ~</code>"

    using = %{
      "since" => "2026-11-16T18:00:00Z",
      "doing" => [%{"type" => "wardrik.tool_call.started", "tool" => %{"name" => "claude"}}]
    }

    html = render_component(Drafts, id: "drafts", doing: using)
    assert html =~ "Using claude"
    assert html =~ ~s(data-since="2026-11-16T18:00:00Z")

    thinking = %{"doing" => [%{"type" => "wardrik.message.started"}]}
    assert render_component(Drafts, id: "drafts", doing: thinking) =~ "Thinking"
  end

  test "shows items that are new or changed, and replaces them all once one is gone" do
    ask = %{"id" => "m1", "kind" => "user", "text" => "Hi"}
    run = %{"id" => "r1", "kind" => "run", "status" => "running"}
    done = %{run | "status" => "completed"}

    socket =
      %Phoenix.LiveView.Socket{
        private: %{live_temp: %{}, lifecycle: %Phoenix.LiveView.Lifecycle{}}
      }
      |> Timeline.init()
      |> Timeline.put_items([ask, run])

    assert list_inserted(socket) == [ask, run]

    socket =
      socket
      |> mark_sent()
      |> Timeline.put_items([ask, done])

    assert list_inserted(socket) == [done]
    refute socket.assigns.streams.items.reset?

    socket =
      socket
      |> mark_sent()
      |> Timeline.put_items([done])

    assert list_inserted(socket) == [done]
    assert socket.assigns.streams.items.reset?
  end

  defp list_inserted(socket) do
    socket.assigns.streams.items.inserts
    |> Enum.reverse()
    |> Enum.map(&elem(&1, 2))
  end

  defp mark_sent(socket),
    do: update_in(socket.assigns.streams.items, &Phoenix.LiveView.LiveStream.prune/1)

  test "draws the pieces of an answer together, and keeps it until the timeline holds it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")
    message = %{"message" => %{"id" => "m9"}}

    for delta <- ["One.\n\n", "Tw", "o."] do
      data = Map.put(message, "delta", delta)
      event = %{"type" => "wardrik.message.delta", "data" => data}
      send(view.pid, {WardrikWeb.Follow, {:event, event, nil}})
    end

    send(view.pid, {Timeline, :draw})
    render(view)
    assert has_element?(view, "#draft-m9 p", "One.")
    assert has_element?(view, "#draft-m9 p", "Two.")

    event = %{"type" => "wardrik.message.completed", "data" => message}
    send(view.pid, {WardrikWeb.Follow, {:event, event, nil}})
    render(view)
    assert has_element?(view, "#draft-m9 p", "Two.")

    send(view.pid, {WardrikWeb.Follow, :reload})
    render(view)
    refute has_element?(view, "#draft-m9")
  end

  test "splits markdown into blocks, and keeps code and lists whole" do
    code = "```elixir\na\n\nb\n```"

    assert Drafts.split_blocks("") == []
    assert Drafts.split_blocks("One.\n\nTwo") == [{"One.\n\n", 0}, {"Two", 1}]

    assert Drafts.split_blocks("One.\n\n#{code}\n\nTwo") ==
             [{"One.\n\n", 0}, {code <> "\n\n", 1}, {"Two", 2}]

    assert Drafts.split_blocks("```\na\n\nb") == [{"```\na\n\nb", 0}]
    assert Drafts.split_blocks("1. a\n\n2. b\n\n   c") == [{"1. a\n\n2. b\n\n   c", 0}]
  end

  test "folds older conversations, and names a channel's threads by when they started", %{
    conn: conn
  } do
    {:ok, _view, html} = live(conn, "/ops/chat/digest")

    assert html =~ "slack 2026-11-16 00:00"
    assert html =~ "2 older"
  end

  test "drops raw HTML and unsafe links from markdown" do
    html =
      render_component(&Timeline.markdown/1,
        text: "**bold** <script>alert(1)</script> [x](javascript:alert(1))"
      )

    assert html =~ "<strong>bold</strong>"
    refute html =~ "<script>"
    refute html =~ "javascript:"
  end
end
