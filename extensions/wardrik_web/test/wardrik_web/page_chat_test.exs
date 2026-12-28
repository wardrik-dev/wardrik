defmodule WardrikWeb.PageChatTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WardrikWeb.Test.Server
  alias WardrikWeb.Test.Servers

  @endpoint WardrikWeb.Test.Endpoint

  setup do
    Servers.reset()
    Server.put_assistant_items([])
    on_exit(fn -> Server.put_assistant_items([]) end)

    conn = build_conn()
    %{conn: Plug.Test.init_test_session(conn, %{"user" => "ana"})}
  end

  defp find_ask(id) do
    Server.list_asks()
    |> Enum.filter(&(elem(&1, 0) == id))
    |> List.last()
  end

  defp run(status, steps, interrupts \\ []),
    do: %{
      "id" => "run-r9",
      "kind" => "run",
      "status" => status,
      "steps" => steps,
      "interrupts" => interrupts
    }

  defp save_step(status, arguments, error \\ nil),
    do: %{
      "id" => "tool-call_9",
      "type" => "tool",
      "name" => "server_save",
      "status" => status,
      "arguments" => arguments,
      "error" => error
    }

  defp show(view, items) do
    Server.put_assistant_items(items)
    send(view.pid, {WardrikWeb.Follow, :reload})
    render(view)
  end

  @linear %{"owner" => "acme", "name" => "linear", "url" => "https://linear.test/mcp"}

  test "a button at the lower right opens a chat that knows the page and offers prompts", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/servers")

    assert has_element?(view, "#page-chat-open[data-open=false]", "Ask the assistant")
    assert has_element?(view, "#page-chat[data-open=false]")

    view
    |> element("#page-chat-open")
    |> render_click()

    assert has_element?(view, "#page-chat[data-open=true]")
    assert has_element?(view, "#page-chat-prompts .prompt", "Add an MCP server from its URL")

    assert has_element?(
             view,
             "#page-chat .composer-menu a[href*='/ops/chat/assistant']",
             "Full page"
           )

    assert has_element?(view, "#page-chat .composer-menu a[href*='tab=files']", "Files")

    view
    |> element(".prompt", "Add an MCP server from its URL")
    |> render_click()

    render_async(view)

    assert {"agent.ask", %{"agent" => "assistant", "conversation" => "conv_" <> _id} = input} =
             find_ask("agent.ask")

    assert input["content"] == "Add an MCP server from its URL"
    assert input["context"] =~ "The person is writing from the dashboard's MCP servers page."
    assert input["context"] =~ "The form saves for the ana owner."
    assert input["context"] =~ "The ana owner has no servers."
    assert input["context"] =~ "The acme owner has these servers: github, crm."
    assert input["context"] =~ "The deployment owner has these servers: search."
    assert input["context"] =~ "call server_save with the owner ana"
  end

  test "the form says the assistant works, then fills in from its call and approves it on Save",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/servers")

    view
    |> element("#page-chat-open")
    |> render_click()

    show(view, [run("running", [])])
    assert has_element?(view, "#settings-form[data-call=working]")
    assert has_element?(view, "#page-chat-working")

    waiting = %{"id" => "int_9", "tool_call_id" => "call_9"}
    show(view, [run("waiting", [save_step("running", @linear)], [waiting])])

    assert has_element?(view, "#settings-form[data-call=waiting]")

    assert has_element?(
             view,
             "#settings-call",
             "Press Save to let the assistant save the server."
           )

    assert has_element?(view, "input[name=name][value=linear]")
    assert has_element?(view, "input[value='https://linear.test/mcp']")

    view
    |> form("#settings-form")
    |> render_submit()

    render_async(view)
    assert {"agent.approve", %{"interrupt" => "int_9"}} = find_ask("agent.approve")

    show(view, [run("completed", [save_step("ok", @linear)])])

    assert has_element?(
             view,
             "#settings-form[data-call=saved]",
             "The assistant saved the server."
           )
  end

  test "the form shows the assistant's error, and the person's own Save turns its call down", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/servers")

    view
    |> element("#page-chat-open")
    |> render_click()

    failed = save_step("error", @linear, "The URL isn't public.")
    show(view, [run("completed", [failed])])
    assert has_element?(view, "#settings-call", "couldn't save the server. The URL isn't public.")

    waiting = %{"id" => "int_9", "tool_call_id" => "call_9"}
    show(view, [run("waiting", [save_step("running", @linear)], [waiting])])

    view
    |> form("#settings-form", %{"input" => %{"url" => "https://linear.test/other"}})
    |> render_submit()

    render_async(view)

    assert {"agent.deny", %{"interrupt" => "int_9", "reason" => reason}} = find_ask("agent.deny")
    assert reason =~ "saved their own version"
    assert render(view) =~ "https://linear.test/other"
  end

  test "Discard turns the assistant's call down, and a new chat starts a new conversation", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/servers")

    view
    |> element("#page-chat-open")
    |> render_click()

    waiting = %{"id" => "int_9", "tool_call_id" => "call_9"}
    show(view, [run("waiting", [save_step("running", @linear)], [waiting])])

    view
    |> element("#settings-call button", "Discard")
    |> render_click()

    render_async(view)
    assert {"agent.deny", %{"interrupt" => "int_9", "reason" => reason}} = find_ask("agent.deny")
    assert reason =~ "discarded"
    refute has_element?(view, "input[name=name][value=linear]")

    streams = Server.list_streams()
    {"agent.timeline", %{"conversation" => first}} = List.last(streams)

    Server.put_assistant_items([])

    view
    |> element("#page-chat button", "New chat")
    |> render_click()

    refute has_element?(view, "#settings-call")

    streams = Server.list_streams()
    assert {"agent.timeline", %{"conversation" => second}} = List.last(streams)

    assert second != first

    view
    |> element("#page-chat button", "Close")
    |> render_click()

    assert has_element?(view, "#page-chat[data-open=false]")
  end

  for {path, label, prompt} <- [
        {"knowledge", "Knowledge", "What do my agents know?"},
        {"policies", "Policies", "Explain these policies"},
        {"connections", "Connections", "Which accounts should I connect?"}
      ] do
    test "the #{label} page has the chat too", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/ops/#{unquote(path)}")

      view
      |> element("#page-chat-open")
      |> render_click()

      view
      |> element("#page-chat-prompts .prompt", unquote(prompt))
      |> render_click()

      render_async(view)

      assert {"agent.ask", %{"agent" => "assistant"} = input} = find_ask("agent.ask")
      assert input["content"] == unquote(prompt)
      assert input["context"] =~ "dashboard's #{unquote(label)} page."
    end
  end

  for {path, label, prompt, seen} <- [
        {"health", "Health", "What should I fix first?", "- mcp notes: failed. doesn't answer"},
        {"nodes", "Nodes", "Is any node under strain?", "- wardrik@box1: 12 agents, up 1d"},
        {"settings", "Settings", "What does each setting here do?", "- max_per_node: 200"}
      ] do
    test "the #{label} page has a chat that answers questions about what it shows", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/ops/#{unquote(path)}")
      render_async(view)

      view
      |> element("#page-chat-open")
      |> render_click()

      assert has_element?(view, "#page-chat-prompts .sub", "Ask it")
      refute has_element?(view, "#page-chat-prompts .sub", "add or change")

      view
      |> element("#page-chat-prompts .prompt", unquote(prompt))
      |> render_click()

      render_async(view)

      assert {"agent.ask", %{"agent" => "assistant"} = input} = find_ask("agent.ask")
      assert input["content"] == unquote(prompt)
      assert input["context"] =~ "dashboard's #{unquote(label)} page."
      assert input["context"] =~ unquote(seen)
    end
  end

  test "the Health page tells the assistant which secrets are missing and what each is for", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/ops/health")
    render_async(view)

    view
    |> element("#page-chat-open")
    |> render_click()

    view
    |> form("#page-chat .composer")
    |> render_submit(%{"content" => "Why did mcp notes fail?"})

    render_async(view)

    assert {"agent.ask", input} = find_ask("agent.ask")
    assert input["context"] =~ "These secrets are missing:"
    assert input["context"] =~ "A Brave Search API key."
  end

  test "the Policies page describes the policy that is open, and shows the answer", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/ops/policies?owner=deployment&policy=careful")

    view
    |> element("#page-chat-open")
    |> render_click()

    view
    |> form("#page-chat .composer")
    |> render_submit(%{"content" => "Why does echo ask?"})

    render_async(view)

    assert {"agent.ask", input} = find_ask("agent.ask")
    assert input["context"] =~ "The acme owner has these policies: coding."
    assert input["context"] =~ "The deployment owner has these policies: careful."
    assert input["context"] =~ "The person has the policy careful open."

    answer = %{
      "id" => "run-r1",
      "kind" => "run",
      "status" => "completed",
      "steps" => [%{"id" => "s1", "type" => "text", "text" => "Echo asks a person first."}]
    }

    show(view, [answer])

    assert has_element?(view, "#page-chat", "Echo asks a person first.")
  end
end
