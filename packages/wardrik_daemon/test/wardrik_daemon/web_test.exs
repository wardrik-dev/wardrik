defmodule WardrikDaemon.WebTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2, html_response: 2, init_test_session: 2]
  import Phoenix.LiveViewTest
  import WardrikDaemon.Test

  alias WardrikDaemon.CLI
  alias WardrikDaemon.Client
  alias WardrikDaemon.Tokens

  @endpoint WardrikDaemon.Web.Endpoint

  defp daemon(context, web, agents \\ []) do
    context = dirs(context)
    port = free_port()

    write(context, "config.yaml", """
    org: payments
    http: {port: #{port}}
    web: {enabled: #{web}}
    defaults: {model: #{model()}}
    allow_private_urls: true
    """)

    write(context, "agents/helper.md", "---\ndescription: Helps.\n---\nYou help.\n")
    for agent <- agents, do: write(context, "agents/#{agent}.md", "---\n---\nYou help.\n")

    context = start_daemon(context)

    Map.merge(context, %{
      url: "http://127.0.0.1:#{port}",
      admin: %Client{url: "http://127.0.0.1:#{port}", secret: admin_secret(context)}
    })
  end

  defp admin_secret(context) do
    {:ok, %{secret: secret}} =
      WardrikDaemon.Tokens.create(context.daemon_store,
        name: "test",
        subject: "user:admin",
        expires: DateTime.add(DateTime.utc_now(), 1, :day)
      )

    secret
  end

  defp create_token(context, subject) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :day)
      )

    secret
  end

  defp fetch(url, cookie \\ nil),
    do:
      Req.get!(url,
        redirect: false,
        retry: false,
        headers: if(cookie, do: [cookie: cookie], else: [])
      )

  test "connects the page's socket behind a proxy that ends TLS, and refuses other sites",
       context do
    %{url: url} = daemon(context, true)
    proxied = [{"host", "agents.acme.example"}, {"x-forwarded-proto", "https"}]

    assert handshake(url, [{"origin", "https://agents.acme.example"} | proxied]) == 101
    assert handshake(url, [{"origin", "https://other.example"} | proxied]) == 403
    assert handshake(url, [{"origin", "http://agents.acme.example"} | proxied]) == 403
  end

  defp handshake(url, headers) do
    %{port: port} = URI.parse(url)

    key =
      16
      |> :crypto.strong_rand_bytes()
      |> Base.encode64()

    headers =
      headers ++
        [
          {"connection", "upgrade"},
          {"upgrade", "websocket"},
          {"sec-websocket-version", "13"},
          {"sec-websocket-key", key}
        ]

    lines = Enum.map(headers, fn {name, value} -> [name, ": ", value, "\r\n"] end)
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    path = "/web/live/websocket?vsn=2.0.0"
    :ok = :gen_tcp.send(socket, ["GET ", path, " HTTP/1.1\r\n", lines, "\r\n"])
    {:ok, "HTTP/1.1 " <> <<status::binary-size(3)>> <> _rest} = :gen_tcp.recv(socket, 0, 5_000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  test "signs in with a link, serves the dashboard and its pages, and signs out", context do
    context = daemon(context, true)

    assert fetch(context.url <> "/web").status == 302
    assert fetch(context.url <> "/web/sign-in").body =~ "wardrik web"

    assert {:ok, %{"url" => link}} = Client.run(context.admin, "tokens.web", %{})
    assert link =~ context.url <> "/web/sign-in?code="

    signed_in = fetch(link)
    assert signed_in.status == 302
    assert Req.Response.get_header(signed_in, "location") == ["/web/chat"]
    [cookie] = Req.Response.get_header(signed_in, "set-cookie")
    cookie = hd(String.split(cookie, ";"))

    assert fetch(context.url <> "/web", cookie).body =~
             "All agents you can access."

    # With one agent, the chat opens it, by name.
    opened = fetch(context.url <> "/web/chat", cookie)
    [chat] = Req.Response.get_header(opened, "location")
    assert chat =~ "/web/chat/"
    assert fetch(context.url <> chat, cookie).body =~ ~s(placeholder="Message helper")

    for {page, text} <- [
          {"secrets", "New secret"},
          {"servers", "New server"},
          {"x/tokens", "Create a token"}
        ],
        do: assert(fetch(context.url <> "/web/" <> page, cookie).body =~ text, page)

    assert fetch(link).body =~ "expired or was used"
    assert %{status: 404, body: "Not Found"} = fetch(context.url <> "/web/no-such-page", cookie)
    assert %{status: 404, body: "Not Found"} = fetch(context.url <> "/web/no-such-page")
    assert fetch(context.url <> "/web/sign-in?code=nope").body =~ "expired"
    assert fetch(context.url <> "/web/sign-out", cookie).body =~ "signed out"
    assert fetch(context.url <> "/web", cookie).status == 302
  end

  defp web(context, argv, env) do
    env =
      context.env
      |> Map.merge(%{"WARDRIK_URL" => context.url, "WARDRIK_TOKEN" => context.admin.secret})
      |> Map.merge(env)

    run = fn -> send(self(), {:status, CLI.main(["web" | argv], env: env)}) end
    output = capture_io(run)
    assert_received {:status, 0}
    output
  end

  test "wardrik web opens the link in the browser, or prints it", context do
    context = daemon(context, true)
    browser = browser()

    opened = start_reading(browser)
    output = web(context, [], %{"BROWSER" => browser.script})
    assert output =~ "Opened the chat in your browser"
    url = opened.()
    assert output =~ url
    signed_in = fetch(url)
    assert Req.Response.get_header(signed_in, "location") == ["/web/chat"]

    printed = web(context, ["--print"], %{"BROWSER" => browser.script})
    assert printed =~ ~r"^http://127.0.0.1:\d+/web/sign-in\?code=\S+\n$"
    refute_receive {_port, {:data, _args}}, 100

    opened = start_reading(browser)
    web(context, ["helper"], %{"BROWSER" => browser.script})

    chat =
      opened.()
      |> fetch()
      |> Req.Response.get_header("location")

    assert ["/web/chat/" <> _id] = chat

    remote = web(context, [], %{"SSH_CONNECTION" => "10.0.0.2 50000 10.0.0.1 22"})
    assert remote =~ "Open this link within two minutes"
    assert remote =~ "ssh -L"
  end

  test "a sign-in link opens the chat with the agent it names", context do
    context = daemon(context, true)

    assert {:ok, %{"url" => link}} =
             Client.run(context.admin, "tokens.web", %{"agent" => "agt_1/x"})

    signed_in = fetch(link)
    assert Req.Response.get_header(signed_in, "location") == ["/web/chat/agt_1%2Fx"]

    assert {:error, "invalid_request", _message} =
             Client.run(context.admin, "tokens.web", %{"page" => "/admin"})
  end

  test "is off with web.enabled false", context do
    context = daemon(context, false)

    assert {:error, "not_found", _message} = Client.run(context.admin, "tokens.web", %{})
    assert fetch(context.url <> "/web").status == 404
  end

  test "a sign-in lasts web.session_days, and starts over as pages load", context do
    context = daemon(context, "true, session_days: 2")
    store = context.daemon_store

    assert {:ok, %{"url" => link}} = Client.run(context.admin, "tokens.web", %{})
    fetch(link)

    assert [signed_in] =
             for(token <- Tokens.list(store), token.name == "web dashboard", do: token)

    assert_in_delta DateTime.diff(signed_in.expires, DateTime.utc_now(), :hour), 48, 1

    {:ok, %{token: short, secret: secret}} =
      Tokens.create(store,
        name: "web dashboard",
        subject: "user:admin",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    conn = init_test_session(build_conn(), %{"wardrik_token" => secret})
    {:ok, _view, _html} = live(conn, "/web/secrets")
    [renewed] = for(token <- Tokens.list(store), token.id == short.id, do: token)
    assert_in_delta DateTime.diff(renewed.expires, DateTime.utc_now(), :hour), 48, 1
  end

  test "a settings page chats with the assistant of the person's org", context do
    context = daemon(context, true, ["assistant"])
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})

    {:ok, %{"agents" => [%{"id" => assistant}]}} =
      Client.run(context.admin, "agents.find", %{"owner" => "payments", "name" => "assistant"})

    {:ok, servers, _html} = live(conn, "/web/servers")
    assert has_element?(servers, "#page-chat-open", "Ask the assistant")

    servers
    |> element("#page-chat-open")
    |> render_click()

    servers
    |> element(".prompt", "Add an MCP server from its URL")
    |> render_click()

    render_async(servers)

    {:ok, %{"conversations" => [conversation]}} =
      Client.run(context.admin, "conversations.list", %{"agent" => assistant})

    assert conversation["title"] == "Add an MCP server from its URL"
    assert WardrikDaemon.SettingsTools.save_tool("servers") == "server_save"
  end

  test "saves and removes secrets, servers and tokens from their pages", context do
    context = daemon(context, true)
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})

    {:ok, secrets, _html} = live(conn, "/web/secrets")

    assert render_submit(secrets, "save", %{"name" => "api", "input" => %{}}) =~
             "Enter a name, a purpose and a value."

    html =
      render_submit(secrets, "save", %{
        "name" => "api",
        "input" => %{"purpose" => "api_key", "value" => "s3cret"}
      })

    assert html =~ "Saved api."
    refute html =~ "s3cret"

    assert render_click(secrets, "remove", %{"name" => "api"}) =~ "Removed api."
    assert render_change(element(secrets, "#owner-picker"), %{"owner" => "payments"})

    {:ok, servers, _html} = live(conn, "/web/servers")
    assert render_submit(servers, "save", %{"name" => "", "input" => %{}}) =~ "flash error"

    input = %{"url" => "http://127.0.0.1:1/mcp", "auth" => %{"__variant" => "0"}}
    render_change(servers, "change", %{"name" => "docs", "input" => input})
    assert render_submit(servers, "save", %{"name" => "docs", "input" => input}) =~ "Saved docs."

    render_click(servers, "open", %{"name" => "docs"})
    assert has_element?(servers, "#f-setting-name[readonly][value=docs]")
    assert has_element?(servers, "input[name='input[url]'][value='http://127.0.0.1:1/mcp']")
    assert render_click(servers, "remove", %{"name" => "nope"}) =~ "nope"

    {:ok, computers, _html} = live(conn, "/web/computers")
    render_click(computers, "form-add", %{"path" => ~s(["secrets"])})
    assert has_element?(computers, "#settings-form [name^='input[secrets][0]']")
    render_click(computers, "form-remove", %{"path" => ~s(["secrets","0"])})

    input = %{"image" => "node:24", "cpus" => "4"}
    render_change(computers, "change", %{"name" => "app", "input" => input})

    assert render_submit(computers, "save", %{"name" => "app", "input" => input}) =~
             "Saved app."

    render_click(computers, "open", %{"name" => "app"})
    assert has_element?(computers, "#f-setting-name[readonly][value=app]")
    assert has_element?(computers, "input[name='input[image]'][value='node:24']")
    assert render_click(computers, "remove", %{"name" => "app"}) =~ "Removed app."

    port = free_port()

    start_supervised!(
      {Bandit, plug: {WardrikDaemon.Test.Notes, self()}, port: port, ip: {127, 0, 0, 1}}
    )

    url = "http://127.0.0.1:#{port}"
    {:ok, apis, _html} = live(conn, "/web/apis")
    input = %{"openapi" => url <> "/openapi.json", "base_url" => url}
    render_change(apis, "change", %{"name" => "notes", "input" => input})
    assert render_submit(apis, "save", %{"name" => "notes", "input" => input}) =~ "Saved notes."

    render_click(apis, "open", %{"name" => "notes"})
    assert has_element?(apis, "input[name='input[base_url]'][value='#{url}']")
    assert render_click(apis, "remove", %{"name" => "notes"}) =~ "Removed notes."

    {:ok, tokens, _html} = live(conn, "/web/x/tokens")
    assert render_submit(tokens, "create", %{"input" => %{"name" => ""}}) =~ "flash error"

    input = %{"name" => "laptop", "subject" => "user:payments/@ana"}
    render_change(tokens, "change", %{"input" => input})
    assert render_submit(tokens, "create", %{"input" => input}) =~ "laptop"
    render_click(tokens, "dismiss", %{})

    issued = WardrikDaemon.Tokens.list(context.daemon_store)

    [%{"id" => id}] =
      for token <- Enum.map(issued, &WardrikDaemon.Tokens.json/1),
          token["name"] == "laptop",
          do: token

    assert render_click(tokens, "revoke", %{"id" => id}) =~ "Revoked the token."
  end

  test "uploads, searches and edits an agent's files", context do
    context = daemon(context, true)
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})
    {:ok, %{"agents" => [%{"id" => id}]}} = Client.run(context.admin, "agents.list", %{})

    page = get(conn, "/web/agents/#{id}?tab=files")
    assert html_response(page, 200) =~ ~s(class="on">Files)

    {:ok, view, html} = live(conn, "/web/agents/#{id}?tab=files")
    assert html =~ "No files yet."

    view
    |> file_input("#upload-form", :files, [%{name: "brief.md", content: "# Launch brief"}])
    |> render_upload("brief.md")

    assert render(view) =~ "Uploaded brief.md."

    view
    |> form("#file-search", %{"query" => "launch"})
    |> render_change()

    html =
      view
      |> element(".file-list a", "brief.md")
      |> render_click()

    assert html =~ "<h1>Launch brief</h1>"

    view
    |> element(".files button", "Edit")
    |> render_click()

    view
    |> form("#file-form", %{"content" => "# Final brief"})
    |> render_submit()

    assert render(view) =~ "<h1>Final brief</h1>"
  end

  test "creates an agent, and a copy of one that a file defines", context do
    context = daemon(context, true)
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})
    {:ok, view, _html} = live(conn, "/web/new")

    {:ok, _view, html} =
      view
      |> form("#new-agent", %{
        "agent_id" => "scout",
        "input" => %{"instructions" => "You scout."}
      })
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Created scout."
    assert html =~ "You scout."

    {:ok, %{"agents" => [%{"id" => helper}]}} =
      Client.run(context.admin, "agents.find", %{"owner" => "payments", "name" => "helper"})

    {:ok, view, _html} = live(conn, "/web/agents/#{helper}?tab=definition")

    view
    |> element("button", "Save as new agent")
    |> render_click()

    {:ok, _view, html} =
      view
      |> form("#definition-form")
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Created helper-2."
  end

  test "offers the models of the providers it has a key for, once it can read the secrets",
       context do
    context = daemon(context, true)
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})
    option = "#f-model-picker option[value^='mistral:']"

    {:ok, view, _html} = live(conn, "/web/new")
    refute has_element?(view, option)

    {:ok, _saved} =
      Client.run(context.admin, "secrets.put", %{
        "owner" => "deployment",
        "name" => "MISTRAL_API_KEY",
        "purpose" => "api_key",
        "value" => "s3cret"
      })

    {:ok, view, html} = live(conn, "/web/new")
    assert has_element?(view, option)
    refute html =~ "s3cret"

    member = create_token(context, "user:payments/@ana")
    conn = init_test_session(build_conn(), %{"wardrik_token" => member})
    {:ok, view, _html} = live(conn, "/web/new")
    refute has_element?(view, option)
  end

  test "checks the deployment and saves the secrets it's missing", context do
    context = daemon(context, true)
    write(context, "agents/finder.md", "---\ntools: [web_search]\n---\nYou find.\n")
    write(context, "agents/broken.md", "---\ntools: [\n---\nYou fail.\n")
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})

    {:ok, health, html} = live(conn, "/web/health")
    assert html =~ "Checking…"

    html = render_async(health, 20_000)
    assert html =~ "failed"
    assert html =~ "config.yaml reads"
    assert html =~ "broken"
    assert html =~ "agent finder&#39;s web_search"

    html =
      health
      |> form("#secret-BRAVE_API_KEY", %{"value" => "s3cret"})
      |> render_submit()

    assert html =~ "Saved BRAVE_API_KEY."
    refute html =~ "s3cret"
    refute has_element?(health, "#secret-BRAVE_API_KEY")
    refute html =~ "Restart it"
    assert render_async(health, 20_000) =~ "web_search has a key"
  end

  test "returns the checks and the missing secrets over HTTP", context do
    context = daemon(context, true)
    write(context, "agents/finder.md", "---\ntools: [web_search]\n---\nYou find.\n")

    assert {:ok, %{"checks" => checks, "missing" => missing}} =
             Client.run(context.admin, "health.check", %{})

    assert %{"status" => "ok"} = Enum.find(checks, &(&1["name"] == "config"))
    secret = Enum.find(missing, &(&1["name"] == "BRAVE_API_KEY"))
    assert %{"purpose" => "api_key", "restart" => false, "link" => "https://" <> _rest} = secret

    secret = create_token(context, "user:payments/@ana")
    ana = %{context.admin | secret: secret}
    assert {:error, "not_found", _why} = Client.run(ana, "health.check", %{})
  end

  test "imports the chosen variables of a pasted .env file", context do
    context = daemon(context, true)
    write(context, "agents/finder.md", "---\ntools: [web_search]\n---\nYou find.\n")
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})
    {:ok, secrets, _html} = live(conn, "/web/secrets?owner=deployment")
    paste = &render_submit(form(secrets, "#env-paste", %{"text" => &1}))

    assert paste.("# nothing\nEMPTY=\n") =~ "That sets no variables."

    html = paste.("export BRAVE_API_KEY='s3cret'\nHOOK_SECRET=h00k\nDATABASE_URL=postgres://x\n")
    assert html =~ "agent finder&#39;s web_search"
    refute html =~ "s3cret"
    assert has_element?(secrets, "input[value=BRAVE_API_KEY][checked]")
    refute has_element?(secrets, "input[value=DATABASE_URL][checked]")

    secrets
    |> form("#env-choose", %{
      "chosen" => ["BRAVE_API_KEY", "HOOK_SECRET"],
      "purpose" => %{"HOOK_SECRET" => "signing_secret"}
    })
    |> render_submit()

    assert render(secrets) =~ "Saved BRAVE_API_KEY, HOOK_SECRET."

    {:ok, %{"secrets" => saved}} =
      Client.run(context.admin, "secrets.list", %{"owner" => "deployment"})

    assert %{"BRAVE_API_KEY" => "api_key", "HOOK_SECRET" => "signing_secret"} ==
             Map.new(saved, &{&1["name"], &1["purpose"]})

    assert paste.("HOOK_SECRET=new") =~ "Replaces the saved one"

    assert secrets
           |> form("#env-choose", %{"chosen" => []})
           |> render_submit() =~ "Choose the variables to save."

    secrets
    |> element("#env-import button", "Cancel")
    |> render_click()

    assert has_element?(secrets, "#env-paste")
  end

  test "hides the checks from a person who may not read the configuration", context do
    context = daemon(context, true)

    secret = create_token(context, "user:payments/@ana")
    conn = init_test_session(build_conn(), %{"wardrik_token" => secret})
    {:ok, health, _html} = live(conn, "/web/health")

    assert render_async(health) =~ "flash error"
    refute has_element?(health, "button", "Check again")
  end

  test "lists notify targets, OAuth apps, connections, ceilings and the configuration", context do
    context = daemon(context, true)
    write(context, "policies/plan.yaml", "budget: {usd: 20.00, per: month}\n")
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})

    {:ok, notify, html} = live(conn, "/web/notify")
    assert html =~ "Notify targets"
    assert render_submit(notify, "save", %{"name" => "", "input" => %{}}) =~ "flash error"
    assert render_click(notify, "remove", %{"name" => "none"}) =~ "flash error"
    render_change(notify, "change", %{"name" => "ops", "input" => %{}})
    render_click(notify, "dismiss", %{})
    render_change(element(notify, "#owner-picker"), %{"owner" => "deployment"})

    {:ok, oauth, html} = live(conn, "/web/oauth")
    assert html =~ "OAuth apps"

    oauth
    |> form("#settings-form", %{
      "name" => "google",
      "input" => %{
        "authorization_endpoint" => "https://accounts.google.com/o/oauth2/auth",
        "token_endpoint" => "https://oauth2.googleapis.com/token",
        "client_id" => "abc"
      }
    })
    |> render_submit()

    assert render(oauth) =~ "google"
    assert render_click(oauth, "remove", %{"name" => "google"}) =~ "Removed google."

    {:ok, prices, html} = live(conn, "/web/prices")
    assert html =~ "Model prices"

    html =
      prices
      |> form("#settings-form", %{
        "name" => "zai_coding_plan:glm-4.7",
        "input" => %{"input" => "1.4", "output" => "4.40", "markup" => "0.1"}
      })
      |> render_submit()

    assert html =~ "Saved zai_coding_plan:glm-4.7."
    assert html =~ "$1.54"
    assert html =~ "$4.84"

    assert render_click(prices, "remove", %{"name" => "zai_coding_plan:glm-4.7"}) =~
             "Removed zai_coding_plan:glm-4.7."

    {:ok, connections, html} = live(conn, "/web/connections")
    assert html =~ "Connections"
    assert render_click(connections, "connect", %{"provider" => "nope"}) =~ "flash error"
    assert render_click(connections, "disconnect", %{"provider" => "nope"}) =~ "flash error"

    assert render_submit(connections, "pair", %{"provider" => "nope", "code" => "AAAA-BBBB"}) =~
             "flash error"

    render_click(connections, "cancel", %{})
    send(connections.pid, :refresh)

    {:ok, _ceilings, html} = live(conn, "/web/x/ceilings")
    assert html =~ "Ceilings"

    {:ok, _config, html} = live(conn, "/web/x/config")
    assert html =~ "config.yaml"
    assert html =~ "wardrik reload"
  end

  test "hides secrets written directly in config.yaml", context do
    context = daemon(context, true)
    write(context, "policies/keys.yaml", "api_key: sk-plain-123\ntoken: ${TOKEN}\n")
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.admin.secret})

    {:ok, _config, html} = live(conn, "/web/x/config")
    refute html =~ "sk-plain-123"
    assert html =~ "(hidden)"
    assert html =~ "${TOKEN}"
  end
end
