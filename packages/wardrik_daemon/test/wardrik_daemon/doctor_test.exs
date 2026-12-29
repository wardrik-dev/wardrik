defmodule WardrikDaemon.DoctorTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import WardrikDaemon.Test

  alias WardrikDaemon.Doctor

  setup context do
    Req.Test.stub(__MODULE__, &slack/1)
    dirs(context)
  end

  defp slack(%Plug.Conn{path_info: ["v1", "openapi.json"], host: "daemon.test"} = conn),
    do: Req.Test.json(conn, %{openapi: "3.1.0"})

  defp slack(%Plug.Conn{path_info: ["v1", "openapi.json"], host: "other.test"} = conn),
    do: Plug.Conn.send_resp(conn, 404, "")

  defp slack(%Plug.Conn{path_info: ["v1", "openapi.json"]} = conn),
    do: Req.Test.transport_error(conn, :timeout)

  defp slack(%Plug.Conn{path_info: ["mcp"]} = conn), do: mcp(conn, [%{name: "search_issues"}])

  defp slack(%Plug.Conn{path_info: ["bot1:good", "getMe"]} = conn),
    do: Req.Test.json(conn, %{ok: true, result: %{id: 999, username: "helper_bot"}})

  defp slack(%Plug.Conn{path_info: ["api", "v10", "users", "@me"]} = conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bot good"] ->
        Req.Test.json(conn, %{id: "999", username: "helper"})

      _refused ->
        conn
        |> Plug.Conn.put_status(401)
        |> Req.Test.json(%{code: 0, message: "401: Unauthorized"})
    end
  end

  defp slack(%Plug.Conn{path_info: ["api", method]} = conn) do
    case {method, Plug.Conn.get_req_header(conn, "authorization")} do
      {"auth.test", ["Bearer xoxb"]} ->
        Req.Test.json(conn, %{ok: true, user: "wardrik", team: "Acme"})

      {"apps.connections.open", _token} ->
        Req.Test.json(conn, %{ok: true, url: "wss://x"})

      _refused ->
        Req.Test.json(conn, %{ok: false, error: "invalid_auth"})
    end
  end

  # Answers as a Streamable HTTP server does: initialize as JSON, tools/list as an event stream.
  defp mcp(conn, tools) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)

    case JSON.decode!(body) do
      %{"method" => "initialize", "id" => id} ->
        conn
        |> Plug.Conn.put_resp_header("mcp-session-id", "s1")
        |> Req.Test.json(%{jsonrpc: "2.0", id: id, result: %{protocolVersion: "2025-06-18"}})

      %{"method" => "notifications/initialized"} ->
        Plug.Conn.send_resp(conn, 202, "")

      %{"method" => "tools/list", "id" => id} ->
        ["s1"] = Plug.Conn.get_req_header(conn, "mcp-session-id")
        message = JSON.encode!(%{jsonrpc: "2.0", id: id, result: %{tools: tools}})

        conn
        |> Plug.Conn.put_resp_content_type("text/event-stream")
        |> Plug.Conn.send_resp(200, "event: message\ndata: #{message}\n\n")
    end
  end

  defp run(env), do: Doctor.run(env, req_options: [plug: {Req.Test, __MODULE__}, retry_delay: 0])

  defp find_check(checks, name), do: for({status, ^name, found} <- checks, do: {status, found})

  defp listening do
    {:ok, socket} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(socket)
    on_exit(fn -> :gen_tcp.close(socket) end)
    port
  end

  test "reads an agent whose model is an endpoint in config.yaml", context do
    write(
      context,
      "config.yaml",
      "models: {endpoints: {local: {model: \"vllm:m\", base_url: \"http://localhost:9931/v1\"}}}\n"
    )

    write(context, "agents/helper.md", "---\nmodel: local\n---\nYou help.\n")

    assert [{:ok, "1 agent file" <> _rest}] = find_check(run(context.env), "agents")
  end

  test "says which agents' saved states the running daemon can't read, and why", context do
    write(context, "config.yaml", "org: acme\n")
    dirs = WardrikDaemon.Dirs.new(context.env)
    token = WardrikDaemon.Dirs.data_home(dirs, "cli_token")

    token
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(token, JSON.encode!(%{id: "t1", secret: "s3cret", url: "http://daemon.test"}))

    why = "it names WardrikPolicy, which this release doesn't have"

    Req.Test.stub(__MODULE__, fn %Plug.Conn{path_info: ["v1", "agents"]} = conn ->
      case Plug.Conn.fetch_query_params(conn).query_params do
        %{"after" => "p2"} ->
          Req.Test.json(conn, %{
            "agents" => [
              %{
                "id" => "acme.older",
                "display_name" => "Older",
                "status" => "unreadable",
                "problem" => why,
                "pending" => 0
              }
            ],
            "next" => nil
          })

        _first ->
          Req.Test.json(conn, %{
            "agents" => [
              %{"id" => "acme.ok", "status" => "asleep", "pending" => 0},
              %{"id" => "acme.old", "status" => "unreadable", "problem" => why, "pending" => 0}
            ],
            "next" => "p2"
          })
      end
    end)

    assert find_check(run(context.env), "saved") == [
             {:fail,
              "acme.old can't start because its saved state can't be read: #{why}. Define the agent again to start it over. For an agent in agents/, run `wardrik reload`."},
             {:fail,
              "Older (acme.older) can't start because its saved state can't be read: #{why}. Define the agent again to start it over. For an agent in agents/, run `wardrik reload`."}
           ]

    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{"agents" => [], "next" => nil}))
    assert find_check(run(context.env), "saved") == [{:ok, "every agent's saved state reads"}]

    File.rm!(token)
    assert find_check(run(context.env), "saved") == []
  end

  test "says each part reads where it does", context do
    env_file =
      write(context, "env", "# keys\nGITHUB_CLIENT_ID=Iv1\nexport SLACK_BOT_TOKEN=xoxb\n")

    File.chmod!(env_file, 0o600)

    write(context, "config.yaml", """
    org: acme
    defaults: {model: #{model()}}
    vault: {keys: ["#{Wardrik.Vault.generate_key()}"]}
    mcp:
      notes: {command: sh}
      github: {url: "http://127.0.0.1:#{listening()}/mcp"}
    oauth:
      providers:
        github: {issuer: https://github.com/login/oauth, client_id: "${GITHUB_CLIENT_ID}", client_secret: "${GITHUB_CLIENT_SECRET}", flow: device}
    channels:
      slack: {type: slack, token: "${SLACK_BOT_TOKEN}", app_token: xapp, members: {U1: user:acme/@maria}, domains: {acme.com: acme}}
    bindings:
      - {org: acme, role: operator, subjects: ["user:acme/@maria"]}
    brave: {api_key: x}
    ssh: {}
    """)

    write(context, "policies/careful.yaml", "ask: [github/*]\n")

    write(
      context,
      "agents/triage.md",
      "---\ntools: [github/*]\npolicy: careful\nchannels: [slack]\n---\nTriage.\n"
    )

    checks = run(context.env)

    assert [{:ok, "#{env_file} sets 2 variables"}] == find_check(checks, "env")

    assert [{:ok, config}, {:warn, "ssh isn't supported here yet, so it's passed over"}] =
             find_check(checks, "config")

    assert config =~ "reads; the vault must hold GITHUB_CLIENT_SECRET"
    assert [{:ok, "1 key from config.yaml, which seals"}] = find_check(checks, "vault")
    assert [{:ok, "runs sh"}] = find_check(checks, "mcp notes")
    assert [{:ok, "lists 1 tool at 127.0.0.1:" <> _port}] = find_check(checks, "mcp github")

    assert [
             {:ok,
              "takes Slack's events over Socket Mode; posts as @wardrik in Acme; 1 member mapped to users, acme.com members to acme, others refused"}
           ] =
             find_check(checks, "channel slack")

    assert [{:ok, "signs people in with a device code" <> _}] = find_check(checks, "oauth")
    assert [{:ok, "1 agent file and 3 policies read"}] = find_check(checks, "agents")
    assert [{:ok, "web_search has a key"}] = find_check(checks, "brave")

    assert capture_io(fn -> assert Doctor.print(checks) == 0 end) =~
             ~r/ok    channel slack  takes/
  end

  test "says which servers list tools, which refuse, and which it can't list", context do
    port = listening()

    Req.Test.stub(__MODULE__, fn
      %Plug.Conn{path_info: ["refused"]} = conn ->
        conn
        |> Plug.Conn.put_status(403)
        |> Req.Test.json(%{error: %{message: "This API key has no access"}})

      conn ->
        mcp(conn, [%{name: "a"}, %{name: "b"}])
    end)

    write(context, "config.yaml", """
    mcp:
      open: {url: "http://127.0.0.1:#{port}/mcp", headers: {x-api-key: k}}
      kept: {url: "http://127.0.0.1:#{port}/mcp", except: [b]}
      refused: {url: "http://127.0.0.1:#{port}/refused"}
      sealed: {url: "http://127.0.0.1:#{port}/mcp", headers: {x-api-key: "${SEALED_KEY}"}}
      github: {url: "http://127.0.0.1:#{port}/mcp", credential: github}
      routed: {credential: routed}
    """)

    checks = run(context.env)

    assert [{:ok, "lists 2 tools at 127.0.0.1:" <> _port}] = find_check(checks, "mcp open")

    assert [{:ok, kept}] = find_check(checks, "mcp kept")
    assert kept =~ ~r/^lists 2 tools at 127.0.0.1:\d+; only and except keep 1$/

    assert [{:fail, refused}] = find_check(checks, "mcp refused")
    assert refused =~ "but initialize gets 403: This API key has no access"

    assert [{:ok, sealed}] = find_check(checks, "mcp sealed")
    assert sealed =~ "the vault holds its headers"

    assert [{:ok, github}] = find_check(checks, "mcp github")
    assert github =~ "each user's account reaches it"

    assert [{:ok, routed}] = find_check(checks, "mcp routed")
    assert routed =~ "the credential routed gives each user's URL"
  end

  test "says whether the credential broker answers", context do
    write(context, "config.yaml", """
    broker: {url: "http://127.0.0.1:#{listening()}/credentials", secret: s, credentials: [gmail]}
    """)

    assert [{:ok, "answers gmail at 127.0.0.1:" <> _port}] =
             find_check(run(context.env), "broker")
  end

  test "says whether each harness runs and each checkout is a repository", context do
    repo =
      Path.join(
        context.env["HOME"] || System.tmp_dir!(),
        "repo-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(repo) end)
    gitconfig = Path.join(repo, ".gitconfig-test")
    File.write!(gitconfig, "[user]\n\tname = Test\n\temail = test@example.com\n")
    git = [{"GIT_CONFIG_GLOBAL", gitconfig}, {"GIT_CONFIG_NOSYSTEM", "1"}]

    for args <- [["init", "-q"], ["commit", "-q", "--allow-empty", "-m", "First"]],
        do:
          {_output, 0} = System.cmd("git", ["-C", repo | args], env: git, stderr_to_stdout: true)

    write(context, "config.yaml", """
    harnesses:
      claude: {command: sh}
      codex: {command: no-such-acp-agent}
    checkouts:
      core: #{repo}
      gone: #{repo}-gone
      based: {path: #{repo}, base: release}
    """)

    checks = run(context.env)

    assert [{:ok, "runs sh"}] = find_check(checks, "harness claude")

    assert [{:fail, "runs no-such-acp-agent, which isn't on this machine's PATH"}] =
             find_check(checks, "harness codex")

    assert [{:ok, "#{repo} is a git repository; new work starts from HEAD"}] ==
             find_check(checks, "checkout core")

    assert [{:fail, "#{repo}-gone isn't a git repository with HEAD"}] ==
             find_check(checks, "checkout gone")

    assert [{:fail, "#{repo} isn't a git repository with release"}] ==
             find_check(checks, "checkout based")
  end

  test "suggests the time zone that every trigger names, while the deployment has none",
       context do
    trigger = "triggers: [{every: '0 9 * * *', timezone: America/Denver, prompt: Go.}]"

    write(
      context,
      "agents/digest.md",
      "---\nmodel: anthropic:claude-haiku-4-5\n#{trigger}\n---\nGo.\n"
    )

    assert [{:warn, "every trigger that sets a time zone uses America/Denver" <> _rest}] =
             find_check(run(context.env), "timezone")

    write(context, "config.yaml", "timezone: America/Denver\n")
    assert find_check(run(context.env), "timezone") == []
  end

  test "reads an agent file that lists a computer", context do
    write(context, "config.yaml", "sprites: {token: t0k}\ncomputers: {app: {image: node}}\n")

    write(
      context,
      "agents/builder.md",
      "---\nmodel: anthropic:claude-haiku-4-5\ntools: [app]\n---\nBuild.\n"
    )

    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{sprites: [], has_more: false}))

    assert [{:ok, "1 agent file" <> _rest}] = find_check(run(context.env), "agents")
  end

  test "says whether computers have a token that the vault holds", context do
    write(context, "config.yaml", "org: acme\n")
    assert find_check(run(context.env), "sprites") == []

    write(context, "config.yaml", "computers: {app: {image: node}}\n")
    assert [{:warn, why}] = find_check(run(context.env), "sprites")
    assert why =~ "wardrik vault put SPRITES_TOKEN --for api_key"

    checks = WardrikDaemon.Doctor.run(context.env, held: ["SPRITES_TOKEN"])
    assert find_check(checks, "sprites") == [{:ok, "computers have a token"}]
  end

  test "says whether the Kubernetes cluster answers", context do
    write(
      context,
      "config.yaml",
      "kubernetes: {kubeconfig: /none/kubeconfig}\ncomputers: {app: {image: node}}\n"
    )

    assert [{:fail, why}] = find_check(run(context.env), "kubernetes")
    assert why =~ "the kubeconfig /none/kubeconfig can't be read"
    assert find_check(run(context.env), "sprites") == []
  end

  test "says whether Sprites takes the token", context do
    write(context, "config.yaml", "sprites: {token: t0k}\ncomputers: {app: {image: node}}\n")

    for {status, body, check} <- [
          {200, %{sprites: [], has_more: false}, {:ok, "answers, with 0 Sprites"}},
          {401, %{error: "Bad token."}, {:fail, "refuses sprites.token: Bad token."}},
          {503, %{error: "Down."}, {:fail, "Sprites answered 503: Down."}}
        ] do
      Req.Test.stub(__MODULE__, fn conn ->
        conn
        |> Plug.Conn.put_status(status)
        |> Req.Test.json(body)
      end)

      assert find_check(run(context.env), "sprites") == [check]
    end
  end

  test "says whether the bucket for shared media answers", context do
    write(
      context,
      "config.yaml",
      "media: {bucket: b, endpoint: https://s3.test, access_key_id: i, secret_access_key: s, public_url: https://m.test}\n"
    )

    for {status, check} <- [
          {200, {:ok, "answers, with 0 shared files"}},
          {403, {:fail, "The bucket b answered 403."}}
        ] do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, status, "<ListBucketResult/>"))
      assert find_check(run(context.env), "media") == [check]
    end
  end

  test "says whether the service for shared media accepts its token", context do
    write(context, "config.yaml", "media: {url: https://m.test/uploads, token: t}\n")

    for {status, check} <- [
          {200, {:ok, "answers"}},
          {401, {:fail, "The media service answered 401."}}
        ] do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, status, ""))
      assert find_check(run(context.env), "media") == [check]
    end
  end

  test "says which of the deployment's secrets shared media needs, and reads them when it can",
       context do
    write(context, "config.yaml", "org: acme\n")
    assert find_check(run(context.env), "media") == []

    saved = %{"media" => %{"url" => "https://m.test/uploads"}}
    req_options = [plug: {Req.Test, __MODULE__}]
    checks = Doctor.run(context.env, saved: saved, req_options: req_options)
    assert [{:warn, why}] = find_check(checks, "media")
    assert why =~ "wardrik vault put MEDIA_TOKEN --for api_key"

    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer sealed"]
      Plug.Conn.send_resp(conn, 200, "")
    end)

    vault = fn "MEDIA_TOKEN" -> {:ok, "sealed"} end

    checks =
      Doctor.run(context.env,
        saved: saved,
        held: ["MEDIA_TOKEN"],
        vault: vault,
        req_options: req_options
      )

    assert find_check(checks, "media") == [{:ok, "answers"}]
  end

  test "says where everything is kept, and whether Postgres answers", context do
    write(context, "config.yaml", "org: acme\n")

    assert [{:ok, "keeps everything on this node's disk" <> _}] =
             find_check(run(context.env), "storage")

    write(
      context,
      "config.yaml",
      "storage: {postgres: {url: \"postgres://u:p@127.0.0.1:#{listening()}/w\"}}\n"
    )

    assert [{:ok, "keeps everything in Postgres at 127.0.0.1:" <> _}] =
             find_check(run(context.env), "storage")

    write(
      context,
      "config.yaml",
      "storage: {postgres: {url: \"postgres://u:p@127.0.0.1:1/w\"}}\n"
    )

    assert [{:fail, "Postgres at 127.0.0.1:1/w doesn't answer: " <> _}] =
             find_check(run(context.env), "storage")

    write(context, "config.yaml", s3("http://127.0.0.1:#{listening()}"))

    assert [{:ok, "keeps everything in the bucket wardrik at http://127.0.0.1:" <> _}] =
             find_check(run(context.env), "storage")

    write(context, "config.yaml", s3("http://127.0.0.1:1"))

    assert [{:fail, "the bucket wardrik at http://127.0.0.1:1 doesn't answer: " <> _}] =
             find_check(run(context.env), "storage")
  end

  defp s3(endpoint),
    do:
      "storage: {s3: {bucket: wardrik, endpoint: \"#{endpoint}\", access_key_id: k, secret_access_key: s}}\n"

  test "checks that base_url leads to this daemon, for the OAuth callback", context do
    oauth = """
    oauth:
      providers:
        mail: {authorization_endpoint: https://mail.test/a, token_endpoint: https://mail.test/t, client_id: x}
    """

    write(context, "config.yaml", "org: acme\nbase_url: http://daemon.test\n" <> oauth)

    assert [{:ok, "http://daemon.test/oauth reaches the daemon"}] =
             find_check(run(context.env), "oauth")

    write(context, "config.yaml", "org: acme\nbase_url: http://other.test\n" <> oauth)

    assert [
             {:fail,
              "http://other.test/v1/openapi.json answered 404, not with this daemon's OpenAPI document" <>
                _}
           ] =
             find_check(run(context.env), "oauth")
  end

  test "says what doesn't read, and why", context do
    env_file = write(context, "env", "A=1\nnot a variable\n")
    File.chmod!(env_file, 0o644)

    write(context, "config.yaml", """
    org: acme
    defaults: {model: #{model()}}
    vault: {keys: [short]}
    mcp:
      notes: {command: no-such-program-here}
      github: {url: "http://127.0.0.1:#{free_port()}/mcp"}
    oauth:
      providers:
        mail: {authorization_endpoint: https://mail.test/a, token_endpoint: https://mail.test/t, client_id: x}
    base_url: http://127.0.0.1:#{free_port()}
    channels:
      quiet: {type: slack, token: t, domains: {acme.com: acme}}
      open: {type: slack, token: t, signing_secret: s}
      talk: {type: discord, token: good}
      refused: {type: discord, token: t}
      phone: {type: telegram, token: "1:good", members: {"1": "user:acme/@ana", "2": "user:acme/@bo", "3": "user:admin"}}
      crew: {type: telegram, token: "1:good", members: {"2": "user:acme/@bo"}, member_groups: [team]}
    bindings:
      - {org: acme, role: operator, subjects: ["user:acme/@ana", "group:team"]}
    """)

    write(context, "agents/broken.md", "---\ntools: [nope]\n---\n")
    write(context, "agents/odd.md", "---\ncolour: red\n---\n")
    write(context, "agents/far.md", "---\norg: globex\n---\n")
    write(context, "agents/lost.md", "---\nworkspace: {shared: {team: \"agent:ghost\"}}\n---\n")

    write(
      context,
      "agents/daily.md",
      "---\ntriggers: [{every: \"0 9 * * *\", prompt: Go.}]\n---\n"
    )

    write(context, "agents/never.md", "---\ntriggers: [{every: never, prompt: Go.}]\n---\n")

    checks = run(context.env)

    assert [{:fail, "#{env_file} can be read by others; chmod 600 it"}] ==
             find_check(checks, "env")

    assert [{:fail, "a key from config.yaml isn't 32 bytes of base64"}] =
             find_check(checks, "vault")

    assert [{:warn, "config.yaml gives web_search no key." <> rest}] = find_check(checks, "brave")
    assert rest =~ "wardrik vault put BRAVE_API_KEY --for api_key"

    assert [{:fail, "runs no-such-program-here, which isn't on this machine's PATH"}] =
             find_check(checks, "mcp notes")

    assert [{:fail, "doesn't answer at 127.0.0.1:" <> _}] = find_check(checks, "mcp github")
    assert [{:fail, "takes nothing from Slack" <> _}] = find_check(checks, "channel quiet")

    assert [{:fail, "Slack refused its token: invalid_auth"}] =
             find_check(checks, "channel open")

    assert [{:ok, "takes Discord's events over its gateway; posts as @helper; add it" <> _}] =
             find_check(checks, "channel talk")

    assert [{:fail, "Discord refused its token: 401: Unauthorized (0)"}] =
             find_check(checks, "channel refused")

    assert [
             {:ok, "asks Telegram for its updates; posts as @helper_bot; start a chat" <> _},
             {:warn, "user:acme/@bo has no role, so that member reaches only agents" <> _}
           ] = find_check(checks, "channel phone")

    assert [{:ok, "asks Telegram for its updates" <> _}] = find_check(checks, "channel crew")

    assert [{:fail, "http://127.0.0.1:" <> why}] = find_check(checks, "oauth")
    assert why =~ "didn't answer within 5 seconds, twice"

    agents = find_check(checks, "agents")
    assert {:fail, "broken.md: There's no tool nope here."} in agents
    assert Enum.any?(agents, fn {:fail, why} -> why =~ "odd.md" end)
    assert Enum.any?(agents, fn {:fail, why} -> why =~ ~s(far.md: is in the org "globex") end)

    assert {:fail,
            "lost.md: workspace.shared.team: names no agent of acme. Name an agent of acme as agent:NAME, such as agent:runbooks."} in agents

    assert Enum.any?(agents, fn {:fail, why} -> why =~ "never.md: A trigger doesn't read" end)
    refute Enum.any?(agents, fn {:fail, why} -> why =~ "daily.md" end)

    capture_io(fn -> assert Doctor.print(checks) > 0 end)

    File.chmod!(env_file, 0o600)

    assert [{:fail, "#{env_file} sets no variable on line 2"}] ==
             find_check(run(context.env), "env")
  end

  test "says whether the deployment holds the search service's token", context do
    write(
      context,
      "config.yaml",
      "services: {web_search: {url: https://s.test, bearer_token: SEARCH_TOKEN}}\n"
    )

    for {opts, status, found} <- [
          {[], :warn, "can't see whether the vault holds SEARCH_TOKEN"},
          {[held: []], :warn, "wardrik vault put SEARCH_TOKEN --for api_key"},
          {[held: ["SEARCH_TOKEN"]], :ok, "has a service and its token"}
        ] do
      assert [{^status, text}] = find_check(Doctor.run(context.env, opts), "web_search")
      assert text =~ found
    end
  end

  test "finds an agent's notify targets in config.yaml, and says when one isn't there", context do
    write(context, "config.yaml", """
    org: acme
    defaults: {model: "anthropic:claude-sonnet-4-5"}
    notify:
      targets:
        audit: {webhook: {url: https://hooks.acme.test/wardrik}}
    """)

    write(context, "agents/watch.md", "---\nnotify: {to: [audit], on: [failed]}\n---\nWatch.\n")
    assert [{:ok, "1 agent file and 3 policies read"}] = find_check(run(context.env), "agents")

    write(context, "agents/lost.md", "---\nnotify: nowhere\n---\nWatch.\n")

    assert [
             {:fail,
              "lost.md: There's no notify target nowhere here, nor a channel that posts in it."}
           ] =
             find_check(run(context.env), "agents")
  end

  test "stops after a config that doesn't read, and says how the command did", context do
    write(context, "config.yaml", "nope: 1\n")
    assert [{:ok, "env", _none}, {:fail, "config", why}] = run(context.env)
    assert why =~ "unknown options [:nope], valid options are: [:name, :org,"

    stderr =
      capture_io(:stderr, fn ->
        capture_io(fn -> assert WardrikDaemon.CLI.main(["doctor"], env: context.env) == 1 end)
      end)

    assert stderr =~ "1 of the checks failed."
  end

  test "says where a policy doesn't read, and where the vault has no key yet", context do
    write(context, "config.yaml", "org: acme\n")
    write(context, "policies/empty.yaml", "")
    checks = run(context.env)

    assert [{:fail, "agents", why}] =
             Enum.filter(checks, &match?({_status, "agents", _found}, &1))

    assert why =~ "empty.yaml: is empty"
    assert [{:ok, "no key yet" <> _}] = find_check(checks, "vault")

    assert find_check(
             run(Map.put(context.env, "WARDRIK_VAULT_KEY", Wardrik.Vault.generate_key())),
             "vault"
           ) ==
             [{:ok, "1 key from WARDRIK_VAULT_KEY, which seals"}]
  end
end
