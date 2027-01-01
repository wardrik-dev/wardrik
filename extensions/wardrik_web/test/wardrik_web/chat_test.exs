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

  test "lists the agents to chat with in a menu on the page, not in the sidebar", %{conn: conn} do
    bo = Plug.Test.init_test_session(build_conn(), %{"user" => "bo"})
    {:ok, view, html} = live(bo, "/ops/chat")

    assert html =~ "Pick an agent to chat with."
    assert has_element?(view, ~s(a[href="/ops/chat/triage"]))
    assert has_element?(view, ~s(.side a.nav.on[href="/ops/chat"]), "Chat")
    assert has_element?(view, ~s(.side a.nav[href="/ops"]), "Agents")
    assert has_element?(view, ~s(.side a.nav[href="/ops/approvals"]), "Approvals")

    {:ok, chat, _html} = live(conn, "/ops/chat/triage")
    assert has_element?(chat, ~s(#agent-menu a[href="/ops/chat/triage"][aria-current]))
    assert has_element?(chat, ~s{#agent-menu a[href="/ops/chat/digest"]:not([aria-current])})
    refute has_element?(chat, ~s(.side a[href="/ops/chat/triage"]))
    assert has_element?(chat, ~s(.side a.nav.on[href="/ops/chat"]))
    assert has_element?(chat, ~s(.side a.nav[href="/ops/audit"]), "Audit")

    {:ok, dashboard, _html} = live(conn, "/ops")
    assert has_element?(dashboard, ~s(a.nav[href="/ops/chat"]), "Chat")
    refute has_element?(dashboard, ".picker")
  end

  test "sends a click on an agent's surface as the person's message", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    plan = %{
      "name" => "pick",
      "userMessage" => "Use the blue plan",
      "context" => %{"plan" => "blue"}
    }

    send(view.pid, {WardrikWeb.Surface, %{"version" => "1.0", "action" => plan}, nil})
    assert render(view) =~ "Use the blue plan"
    render_async(view)

    assert %{"agent" => "triage", "action" => ^plan, "id" => id} = asked = last("agent.ask")
    assert has_element?(view, "#item-msg-#{id}", "Use the blue plan")
    refute Map.has_key?(asked, "data_model")
    refute Map.has_key?(asked, "content")

    pick = Map.delete(plan, "userMessage")

    send(
      view.pid,
      {WardrikWeb.Surface, %{"version" => "1.0", "action" => pick}, %{"plan" => "blue"}}
    )

    assert render(view) =~ "Clicked pick"
    render_async(view)

    assert %{"action" => ^pick, "data_model" => %{"plan" => "blue"}} = last("agent.ask")
  end

  test "chats with an agent: its answers as markdown, approvals, and asking", %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/chat/triage")

    assert html =~ "File the flaky test"
    assert has_element?(view, "h1 button.pick-agent", "Triage desk")
    assert html =~ ~s(placeholder="Message Triage desk")
    assert html =~ "<p>Opening an issue.</p>"
    assert html =~ ~s(<div class="table-scroll"><table>)

    assert has_element?(
             view,
             ~s(#item-m1 time.when[datetime="2026-11-10T18:00:00Z"][data-zone="America/Los_Angeles"]),
             ~r/^Nov 10(, 2026)?, 10:00 AM PST$/
           )

    assert has_element?(
             view,
             ~s|#item-m1 time[title="Tuesday, November 10, 2026, 10:00 AM PST (America/Los_Angeles)"] .zone|,
             "PST"
           )

    assert has_element?(view, ~s(#item-r1 time.when[datetime="2026-11-10T18:00:05Z"]))
    refute html =~ "zai:glm"
    assert html =~ "Open an issue?"
    assert has_element?(view, ~s(a[href="/ops/agents/triage"]), "Details")

    assert has_element?(
             view,
             ~s(#composer-details a[href="/ops/agents/triage?tab=files"]),
             "Files"
           )

    assert has_element?(
             view,
             ~s(#composer-details a[href="/ops/agents/triage?tab=triggers"]),
             "Triggers"
           )

    refute has_element?(view, "#composer-details a", "Timeline")

    sending =
      view
      |> form(".composer", %{"content" => "Any news?"})
      |> render_submit()

    assert sending =~ ~r/class="msg user sending"[^>]*>\s*<div class="text">Any news\?/
    assert_push_event(view, "composer:sent", %{})
    render_async(view)

    assert %{"agent" => "triage", "content" => "Any news?", "id" => id} = last("agent.ask")
    assert has_element?(view, "#item-msg-#{id}.sending")

    stored = %{"id" => "msg-#{id}", "kind" => "user", "text" => "Any news?", "sender" => "ana"}
    send(view.pid, {WardrikWeb.Follow, {:event, %{"items" => [stored]}, nil}})

    assert has_element?(view, "#item-msg-#{id}:not(.sending)", "Any news?")

    html = render(view)
    assert [_before, _after] = String.split(html, "Any news?")

    view
    |> form(".ask form", %{"note" => "ok"})
    |> render_submit()

    assert %{"agent" => "triage", "interrupt" => "toolu_1"} =
             last("agent.approve")
  end

  test "folds the agent's work, and shows what failed, with a link to the run", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    assert has_element?(view, "#item-r1 .work > details > summary", "github/search failed")
    assert has_element?(view, "#item-r1 .work > .sub", "Rate limited.")
    assert has_element?(view, "#item-r1 .work > details > summary", "Used research")
    assert has_element?(view, "#item-r1 .work .call summary", "3 tool calls")
    assert has_element?(view, "#item-r1 .work .call.plain", "Ana approved github/search.")
    assert has_element?(view, "#item-r1 .work .call.plain .said", "Only open issues.")
    assert has_element?(view, "#item-r1 .step.decision.expired", "Nobody answered in time")

    assert has_element?(
             view,
             ~s(#item-r1 a[href="/ops/agents/triage?run=r1&tab=runs"]),
             "Open the run"
           )

    assert has_element?(view, "#item-r1 button[data-copy^='Opening an issue.']", "Copy")
  end

  test "the agent page shows every step in the open", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/agents/triage?conversation=main&tab=timeline")

    refute has_element?(view, ".work")
    assert has_element?(view, "#timeline .step .tool code", "github__search")
  end

  test "starts a new chat, which reads as empty until its first message", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    view
    |> element("button.pick-new")
    |> render_click()

    assert {path, _flash} = assert_redirect(view)
    assert %URI{path: "/ops/chat/triage", query: query} = URI.parse(path)
    assert %{"conversation" => "conv_" <> _id = conversation} = URI.decode_query(query)

    {:ok, _chat, html} = live(conn, path)
    refute html =~ "no such"
    assert html =~ conversation
  end

  test "counts the calls waiting for approval in the menus and the tab's title", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    assert has_element?(view, ~s(#agent-menu a[href="/ops/chat/triage"] .count), "1")
    refute has_element?(view, ~s(#agent-menu a[href="/ops/chat/digest"] .count))
    assert page_title(view) =~ "(1) Triage desk"

    # The open chat shows its own call in line, not as a link to elsewhere.
    refute has_element?(view, ".elsewhere a")

    send(view.pid, :refresh)
    assert has_element?(view, ~s(#agent-menu a[href="/ops/chat/triage"] .count), "1")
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

  test "puts a message the agent didn't get back in the composer", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    view
    |> form(".composer", %{"content" => "fail"})
    |> render_submit()

    assert render_async(view) =~ "too busy to confirm"
    refute has_element?(view, ".msg.user.sending")
    assert_push_event(view, "composer:unsent", %{content: "fail"})
  end

  test "sends a decision while the page goes on, and frees the card when it fails", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    view
    |> form(".ask form", %{"note" => "Go ahead"})
    |> render_submit()

    assert render_async(view) =~ "Approved."
    assert %{"interrupt" => "toolu_1", "note" => "Go ahead"} = last("agent.approve")

    view
    |> form(".ask form", %{"note" => "fail"})
    |> render_submit()

    assert render_async(view) =~ "The agent waits on nothing."
    assert_push_event(view, "timeline:undecided", %{interrupt: "toolu_1"})
  end

  test "shows the newest page, and the page before it once the reader scrolls up", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")

    assert %{"limit" => 30} = last("agent.timeline")
    assert has_element?(view, ~s(#timeline[phx-viewport-top="older"]))
    refute has_element?(view, "#item-m0")

    render_hook(view, "older", %{"id" => "item-m1"})

    assert %{"before" => "m1"} = last("agent.timeline")
    assert has_element?(view, "#item-m0", "Morning")
    refute has_element?(view, "#timeline[phx-viewport-top]")
  end

  test "asks the person to connect an account with a button, and links it only for them", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/chat/triage?conversation=sign-in")

    assert has_element?(view, ".ask.sign-in .why", "Connect gmail")
    assert has_element?(view, ".ask.sign-in .sub", "The agent needs your gmail account.")

    assert has_element?(
             view,
             ~s(.ask.sign-in a.btn[href="https://example.com/connect/gmail"][target="_blank"]),
             "Connect gmail"
           )

    refute has_element?(view, ".ask.sign-in", "Approve")
    refute render(view) =~ "https://example.com/connect."
    assert %{"interrupt" => "toolu_9"} = last("agent.authorization")

    view
    |> element(".ask.sign-in button", "Reject")
    |> render_click()

    render_async(view)
    assert %{"interrupt" => "toolu_9"} = last("agent.deny")

    {:ok, other, _html} = live(conn, "/ops/chat/triage?conversation=sign-in%20other")
    assert has_element?(other, ".ask.sign-in .why", "Connect gmail")
    refute has_element?(other, ".ask.sign-in a.btn")
    assert has_element?(other, ".ask.sign-in", "Only the person that the agent works for")
  end

  test "saves a secret that the agent asks for, and tells the agent without the value", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/chat/triage?conversation=secret%20acme")

    assert has_element?(view, ".ask.secret .why", "Save DEVTO_API_KEY")
    assert has_element?(view, ".ask.secret .sub", "The value is sealed in the vault.")
    assert has_element?(view, ".ask.secret .sub", "Agents that work for other people")
    assert has_element?(view, ~s(.ask.secret input[type="password"]))

    view
    |> form(".ask.secret form", %{"password" => "refused"})
    |> render_submit()

    render_async(view)
    assert has_element?(view, ~s(.ask.secret [role="alert"]), "You can't save secrets of acme.")

    view
    |> form(".ask.secret form", %{"password" => " s3cret-value "})
    |> render_submit()

    render_async(view)

    assert last("secrets.put") == %{
             "name" => "DEVTO_API_KEY",
             "purpose" => "api_key",
             "owner" => "acme",
             "value" => "s3cret-value"
           }

    render_async(view)
    refute render(view) =~ "s3cret-value"

    asked = last("agent.ask")
    assert %{"name" => "secret_saved", "userMessage" => "Saved DEVTO_API_KEY."} = asked["action"]
    refute inspect(asked) =~ "s3cret-value"

    {:ok, own, _html} = live(conn, "/ops/chat/triage?conversation=secret%20acme/@ana")
    refute has_element?(own, ".ask.secret.saved")
    assert has_element?(own, ".ask.secret .sub", "Only the agents of one person")
  end

  test "says that a secret the agent asked for is saved, and replaces the value", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/chat/triage?conversation=secret%20sealed")

    assert has_element?(
             view,
             ".ask.secret.saved",
             "DEVTO_API_KEY is saved and sealed in the vault"
           )

    refute has_element?(view, ".ask.secret input")

    view
    |> element(".ask.secret button", "Replace")
    |> render_click()

    assert has_element?(view, ~s{.ask.secret:not(.saved) input[type="password"]})
  end

  test "keeps the older items it shows while the newest page moves on" do
    [m1, r1, m2, r2, m3] =
      for id <- ~w(m1 r1 m2 r2 m3), do: %{"id" => id, "kind" => "user", "text" => id}

    socket =
      %Phoenix.LiveView.Socket{
        private: %{live_temp: %{}, lifecycle: %Phoenix.LiveView.Lifecycle{}}
      }
      |> Timeline.init()
      |> Timeline.put_timeline(%{"items" => [m2, r2], "more" => true})
      |> mark_sent()
      |> Timeline.put_older(%{"items" => [m1, r1], "more" => false})
      |> mark_sent()
      |> Timeline.put_timeline(%{"items" => [r2, m3], "more" => true})

    assert list_inserted(socket) == [m3]
    refute socket.assigns.streams.items.reset?
    assert Enum.map(socket.assigns.shown, &elem(&1, 0)) == ~w(m1 r1 m2 r2 m3)
    refute socket.assigns.more

    cleared = %{"id" => "m9", "kind" => "user", "text" => "m9"}

    socket =
      socket
      |> mark_sent()
      |> Timeline.put_timeline(%{"items" => [cleared], "more" => false})

    assert socket.assigns.streams.items.reset?
    assert socket.assigns.shown == [{"m9", :erlang.phash2(cleared)}]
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
      |> Timeline.put_timeline(%{"items" => [ask, run]})

    assert list_inserted(socket) == [ask, run]

    socket =
      socket
      |> mark_sent()
      |> Timeline.put_timeline(%{"items" => [ask, done]})

    assert list_inserted(socket) == [done]
    refute socket.assigns.streams.items.reset?

    socket =
      socket
      |> mark_sent()
      |> Timeline.put_timeline(%{"items" => [done]})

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

    for text <- ["One.\n\n", "Tw", "o."] do
      delta = %{"delta" => %{"message" => "m9", "text" => text}}
      send(view.pid, {WardrikWeb.Follow, {:event, delta, nil}})
    end

    send(view.pid, {Timeline, :draw})
    render(view)
    assert has_element?(view, "#draft-m9 p", "One.")
    assert has_element?(view, "#draft-m9 p", "Two.")

    answer = %{"id" => "text-m9", "type" => "text", "text" => "One.\n\nThree.", "live" => false}
    run = %{"id" => "r9", "kind" => "run", "status" => "completed", "steps" => [answer]}
    send(view.pid, {WardrikWeb.Follow, {:event, %{"items" => [run]}, nil}})

    assert render(view) =~ "Three."
    refute has_element?(view, "#draft-m9")
  end

  test "shows each item the stream changes, and starts over where the conversation was cleared",
       %{conn: conn} do
    {:ok, view, html} = live(conn, "/ops/chat/triage")
    assert html =~ "File the flaky test"

    asked = %{"id" => "m9", "kind" => "user", "text" => "Anything else?", "sender" => "ana"}
    send(view.pid, {WardrikWeb.Follow, {:event, %{"items" => [asked]}, nil}})
    assert render(view) =~ "Anything else?"

    send(view.pid, {WardrikWeb.Follow, {:event, %{"items" => [], "cleared" => true}, nil}})
    html = render(view)
    refute html =~ "File the flaky test"
    refute html =~ "Anything else?"
  end

  test "changes a surface where the agent first showed it, and keeps what the person entered", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/chat/triage")
    catalog = "https://wardrik.tech/a2ui/v1/catalog.json"

    create = %{
      "version" => "1.0",
      "createSurface" => %{
        "surfaceId" => "order",
        "catalogId" => catalog,
        "dataModel" => %{"title" => "Order A-1042"}
      }
    }

    components = %{
      "version" => "1.0",
      "updateComponents" => %{
        "surfaceId" => "order",
        "components" => [
          %{"id" => "root", "component" => "Column", "children" => ["title", "note"]},
          %{"id" => "title", "component" => "Text", "text" => %{"@path" => "/title"}},
          %{
            "id" => "note",
            "component" => "TextField",
            "label" => "Note",
            "value" => %{"@path" => "/note"}
          }
        ]
      }
    }

    retitle = %{
      "version" => "1.0",
      "updateDataModel" => %{
        "surfaceId" => "order",
        "path" => "/title",
        "value" => "Order A-1043"
      }
    }

    shown = fn id, messages ->
      step = %{
        "id" => "tool-#{id}",
        "type" => "tool",
        "name" => "show",
        "status" => "ok",
        "arguments" => %{"messages" => messages},
        "result" => %{"surfaces" => ["order"]}
      }

      %{"id" => id, "kind" => "run", "status" => "completed", "steps" => [step]}
    end

    send(
      view.pid,
      {WardrikWeb.Follow, {:event, %{"items" => [shown.("r9", [create, components])]}, nil}}
    )

    assert has_element?(view, "#item-r9-step-0-order-title", "Order A-1042")

    view
    |> element("#item-r9-step-0-order-form")
    |> render_change(%{"_target" => ["text", "/note"], "text" => %{"/note" => "Rush"}})

    send(view.pid, {WardrikWeb.Follow, {:event, %{"items" => [shown.("r10", [retitle])]}, nil}})

    assert has_element?(view, "#item-r10 .sub", "Changed order above.")
    refute has_element?(view, "#item-r10 .surface")

    finished = put_in(shown.("r9", [create, components]), ["status"], "completed")
    send(view.pid, {WardrikWeb.Follow, {:event, %{"items" => [finished]}, nil}})

    assert has_element?(view, "#item-r9-step-0-order-title", "Order A-1043")
    assert has_element?(view, ~s(#item-r9-step-0-order-note input[value="Rush"]))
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

  test "resumes the person's latest chat, and lists their chats by title across agents", %{
    conn: conn
  } do
    latest = "slack.T0123.C024BE91L.1794787200.000100"

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, "/ops/chat")
    assert to == "/ops/chat/digest?conversation=#{latest}"

    {:ok, view, _html} = live(conn, "/ops/chat/triage")
    assert has_element?(view, ~s(#chat-menu a.thread[href="#{to}"]), "Digest for day 0")
    refute has_element?(view, ".side a.thread")

    {:ok, view, _html} = live(conn, to)
    assert has_element?(view, "button.pick-agent", "digest")
    assert has_element?(view, "button.pick-chat", "Digest for day 0")
    assert has_element?(view, ~s(#chat-menu a[href="#{to}"][aria-current="page"]))

    view
    |> element("#chat-search")
    |> render_change(%{"search" => "day 11"})

    assert has_element?(view, "#chat-menu a.thread", "Digest for day 11")
    refute has_element?(view, ~s(#chat-menu a.thread[href="#{to}"]))
    assert has_element?(view, "button.pick-chat", "Digest for day 0")

    html =
      view
      |> element("#chat-search")
      |> render_change(%{"search" => "nothing"})

    assert html =~ "No chat matches."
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
