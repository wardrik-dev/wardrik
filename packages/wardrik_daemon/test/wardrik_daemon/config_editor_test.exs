defmodule WardrikDaemon.ConfigEditorTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2, init_test_session: 2]
  import Phoenix.LiveViewTest
  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.ConfigEditor
  alias WardrikDaemon.SavedConfig
  alias WardrikDaemon.Tokens

  @moduletag shutdown_timeout: 5_000

  @endpoint WardrikDaemon.Web.Endpoint

  setup context do
    context = dirs(context)
    port = free_port()

    write(context, "config.yaml", """
    http: {port: #{port}}
    defaults: {model: #{model()}}
    agents: {max_cpu: 4000}
    models:
      gateway:
        max_concurrency: {openai:gpt-5: 8}
    """)

    context = start_daemon(context)
    ref = :telemetry_test.attach_event_handlers(self(), [[:wardrik_daemon, :started]])
    secret = create_token(context, "user:admin")
    url = "http://127.0.0.1:#{port}"
    Map.merge(context, %{url: url, secret: secret, ref: ref, client: client(url, secret)})
  end

  defp client(url, secret), do: %Client{url: url, secret: secret}

  defp create_token(context, subject) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :day)
      )

    secret
  end

  defp await_restart(%{ref: ref, wardrik: wardrik}) do
    assert_receive {[:wardrik_daemon, :started], ^ref, _measurements, %{wardrik: ^wardrik}},
                   20_000
  end

  test "saves the defaults for agents, the orgs and the workspaces that agents share", context do
    settings = %{
      "defaults" => %{
        "tools" => ["files"],
        "max_iterations" => 12,
        "retries" => %{"attempts" => 2}
      },
      "orgs" => %{"payments" => %{"mcp" => []}},
      "workspace" => %{"shared" => %{"agent:runbooks" => %{"read" => ["agent:triage"]}}}
    }

    capture_log(fn ->
      assert {:ok, %{"saved" => ^settings} = read} =
               Client.run(context.client, "config.save", settings)

      refute Map.has_key?(read, "problem")
      await_restart(context)
    end)

    assert {:ok, %{"events" => events}} = Client.run(context.client, "audit.list", %{})

    assert %{"data" => %{"config" => %{"changed" => changed}}} =
             Enum.find(events, &(&1["type"] == "wardrik.config.saved"))

    assert Enum.sort(changed) ==
             ~w(defaults.max_iterations defaults.retries.attempts defaults.tools orgs workspace.shared)
  end

  test "returns what is saved and what config.yaml sets", context do
    assert {:ok, %{"saved" => saved, "config" => config}} =
             Client.run(context.client, "config.read", %{})

    assert saved == %{}
    assert config["agents"] == %{"max_cpu" => 4000}
    assert config["models"] == %{"gateway" => %{"max_concurrency" => %{"openai:gpt-5" => 8}}}
    assert Map.keys(config) == ["agents", "defaults", "models"]
  end

  test "restarts Wardrik with the saved settings, and config.yaml wins", context do
    settings = %{"agents" => %{"max_per_node" => 123, "max_cpu" => 50}}

    capture_log(fn ->
      assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.save", settings)
      await_restart(context)
    end)

    assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.read", %{})
    assert {:ok, %{"events" => events}} = Client.run(context.client, "audit.list", %{})

    assert %{"data" => %{"config" => %{"changed" => changed}, "actor" => %{"id" => "admin"}}} =
             Enum.find(events, &(&1["type"] == "wardrik.config.saved"))

    assert Enum.sort(changed) == ["agents.max_cpu", "agents.max_per_node"]

    assert {:ok, _same} = Client.run(context.client, "config.save", settings)
    ref = context.ref
    refute_receive {[:wardrik_daemon, :started], ^ref, _measurements, _metadata}, 200
  end

  test "applies model settings while Wardrik runs, and keeps them when the gateway crashes",
       context do
    endpoint = %{"model" => "openai:gpt-5", "base_url" => "http://localhost:9931/v1"}

    settings = %{
      "models" => %{
        "endpoints" => %{"smart" => endpoint, "spare" => endpoint},
        "gateway" => %{"fallbacks" => %{"smart" => ["spare"]}}
      }
    }

    gateway = Module.concat(context.wardrik, Gateway)
    running = Process.whereis(context.wardrik)

    assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.save", settings)
    assert Wardrik.Instance.fetch!(context.wardrik).endpoints["smart"][:model] == "openai:gpt-5"

    assert {:go, "smart", %{models: ["smart", "spare"]}} =
             GenServer.call(gateway, {:admit, "smart"})

    pid = Process.whereis(gateway)
    monitor = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}
    await_child(context.wardrik, WardrikDaemon.ModelGateway, pid)

    assert {:go, "smart", %{models: ["smart", "spare"]}} =
             GenServer.call(gateway, {:admit, "smart"})

    assert {:ok, %{"saved" => %{}}} = Client.run(context.client, "config.save", %{})
    assert Wardrik.Instance.fetch!(context.wardrik).endpoints == %{}
    assert {:go, "smart", %{models: ["smart"]}} = GenServer.call(gateway, {:admit, "smart"})

    assert Process.whereis(context.wardrik) == running
    ref = context.ref
    refute_received {[:wardrik_daemon, :started], ^ref, _measurements, _metadata}
  end

  defp await_child(wardrik, id, killed) do
    children =
      wardrik
      |> Module.concat(Extensions)
      |> Supervisor.which_children()

    case List.keyfind(children, id, 0) do
      {^id, pid, _type, _modules} when is_pid(pid) and pid != killed -> :ok
      _restarting -> await_child(wardrik, id, killed)
    end
  end

  test "refuses settings that don't work, and keeps those it has", context do
    for settings <- [
          %{"storage" => %{}},
          %{"agents" => %{"max_per_node" => 0}},
          %{"defaults" => %{"model" => "nonsense"}},
          %{"models" => %{"endpoints" => %{"a" => %{"model" => "x", "base_url" => "http://b"}}}}
        ] do
      assert {:error, "invalid_request", _why} =
               Client.run(context.client, "config.save", settings)
    end

    assert SavedConfig.read(context.daemon_store) == %{}
  end

  test "only someone with a role on the deployment reads or saves them", context do
    secret = create_token(context, "user:default/@ana")
    ana = client(context.url, secret)

    assert {:error, "not_found", _why} = Client.run(ana, "config.read", %{})
    assert {:error, "not_found", _why} = Client.run(ana, "config.save", %{})
  end

  test "starts without saved settings that stopped working, and says so", context do
    :ok = SavedConfig.put(context.daemon_store, %{"agents" => %{"max_memory" => 500}})

    log =
      capture_log(fn ->
        assert {:ok, %{"problems" => []}} =
                 Client.run(context.client, "deployment.reload", %{})

        await_restart(context)
      end)

    assert log =~ "the settings saved on the dashboard aren't used"
    assert {:ok, %{"problem" => why}} = Client.run(context.client, "config.read", %{})
    assert why =~ "max_memory"
  end

  test "the Settings page shows config.yaml's settings read-only, and saves the others",
       context do
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.secret})
    {:ok, page, html} = live(conn, "/web/settings")

    assert html =~ "Set in configuration"
    refute has_element?(page, "input[name='input[max_cpu]']")
    assert has_element?(page, "input[name='input[max_per_node]']")

    render_click(page, "form-add", %{"path" => ~s(["endpoints"])})
    assert has_element?(page, "input[name='input[endpoints][0][base_url]']")
    render_click(page, "form-remove", %{"path" => ~s(["endpoints","0"])})

    assert render_submit(page, "save", %{"input" => %{}}) =~ "Nothing changed"
    assert render_submit(page, "save", %{"input" => %{"wait" => "x"}}) =~ "wait"

    assert render_submit(page, "save", %{"input" => %{"max_memory" => "900"}}) =~
             "flash error"

    capture_log(fn ->
      assert render_submit(page, "save", %{"input" => %{"max_per_node" => "77"}}) =~
               "The deployment is applying the new settings"

      await_restart(context)
    end)

    {:ok, page, html} = live(conn, assert_patch(page))
    assert html =~ ~s(value="77")
    assert html =~ "The deployment uses the new settings"
    refute render_change(page, "change", %{"input" => %{}}) =~ "The deployment uses the new"
  end

  test "the Settings page reloads the files, and shows what doesn't read", context do
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.secret})
    {:ok, page, _html} = live(conn, "/web/settings")
    assert render_click(page, "reload", %{}) =~ "Read the files again"

    write(context, "policies/broken.yaml", "budget: [\n")

    capture_log(fn ->
      assert render_click(page, "reload", %{}) =~ "kept config.yaml, policies/ and workflows/"
    end)
  end

  test "the Settings page says when someone may not read it", context do
    secret = create_token(context, "user:default/@ana")
    conn = init_test_session(build_conn(), %{"wardrik_token" => secret})
    {:ok, page, html} = live(conn, "/web/settings")

    assert html =~ "flash error"
    refute has_element?(page, "#settings-form")
  end

  test "saves where shared files are kept, and checks it with the secret that's sealed",
       context do
    plug = fn conn, _opts ->
      authorization = Plug.Conn.get_req_header(conn, "authorization")
      status = if authorization == ["Bearer sealed"], do: 200, else: 401
      Plug.Conn.send_resp(conn, status, "")
    end

    service = start_supervised!({Bandit, plug: plug, ip: :loopback, port: 0, startup_log: false})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(service)
    settings = %{"media" => %{"url" => "http://127.0.0.1:#{port}/uploads"}}

    secret = %{
      "owner" => "deployment",
      "name" => "MEDIA_TOKEN",
      "purpose" => "api_key",
      "value" => "sealed"
    }

    assert {:error, "invalid_request", _why} =
             Client.run(
               context.client,
               "config.save",
               put_in(settings, ["media", "token"], "leaked")
             )

    capture_log(fn ->
      assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.save", settings)
      await_restart(context)
    end)

    {:ok, %{"missing" => missing}} = Client.run(context.client, "health.check", %{})
    assert %{"restart" => false} = Enum.find(missing, &(&1["name"] == "MEDIA_TOKEN"))

    assert {:ok, _saved} = Client.run(context.client, "secrets.put", secret)

    {:ok, %{"checks" => checks, "missing" => missing}} =
      Client.run(context.client, "health.check", %{})

    assert %{"status" => "ok", "found" => "answers"} = Enum.find(checks, &(&1["name"] == "media"))
    refute Enum.any?(missing, &(&1["name"] == "MEDIA_TOKEN"))
  end

  test "saves the service that answers web_search, and searches with its token", context do
    plug = fn conn, test ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:searched, Plug.Conn.get_req_header(conn, "authorization"), JSON.decode!(body)})

      {status, answer} =
        case JSON.decode!(body) do
          %{"query" => "refused"} -> {402, %{"error" => "This month's searches are used up."}}
          %{"query" => "busy"} -> {429, %{}}
          _search -> {200, %{"results" => [%{"url" => "https://a.test"}]}}
        end

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, JSON.encode!(answer))
    end

    service =
      start_supervised!(
        {Bandit, plug: {plug, self()}, ip: :loopback, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(service)
    search = %{"url" => "http://127.0.0.1:#{port}/search", "bearer_token" => "SEARCH_TOKEN"}
    settings = %{"services" => %{"web_search" => search}}

    assert {:error, "invalid_request", _why} =
             Client.run(context.client, "config.save", %{"services" => %{"auth" => search}})

    capture_log(fn ->
      assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.save", settings)
      await_restart(context)
    end)

    {:ok, %{"missing" => missing}} = Client.run(context.client, "health.check", %{})
    assert %{"restart" => false} = Enum.find(missing, &(&1["name"] == "SEARCH_TOKEN"))
    refute Enum.any?(missing, &(&1["name"] == "BRAVE_API_KEY"))

    {Wardrik.Search, opts} =
      Wardrik.Instance.fetch!(context.wardrik).capabilities["web_search"]

    context_of_call = Wardrik.Context.new(agent_id: "acme/scout")
    [tool] = Wardrik.Search.tools(context_of_call, opts)

    assert {:error, "This search has no token yet." <> _how} =
             tool.run.(%{query: "elixir"}, context_of_call)

    assert {:ok, _saved} =
             Client.run(context.client, "secrets.put", %{
               "owner" => "deployment",
               "name" => "SEARCH_TOKEN",
               "purpose" => "api_key",
               "value" => "sealed"
             })

    assert {:ok, %{"count" => 1, "results" => [%{"url" => "https://a.test"}]}} =
             tool.run.(
               %{query: "elixir", published_between: "2025-01-01to2025-06-30"},
               context_of_call
             )

    assert_receive {:searched, ["Bearer sealed"], body}

    assert body == %{
             "query" => "elixir",
             "count" => 10,
             "max_tokens" => 4096,
             "published_from" => "2025-01-01",
             "published_to" => "2025-06-30"
           }

    assert {:error, "This month's searches are used up."} =
             tool.run.(%{query: "refused"}, context_of_call)

    assert_raise WardrikDaemon.SearchService.Unavailable, fn ->
      tool.run.(%{query: "busy"}, context_of_call)
    end
  end

  test "saves where events are posted, and signs them with the secret that's sealed", context do
    plug = fn conn, test ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:events, body, Plug.Conn.get_req_header(conn, "x-wardrik-signature")})
      Plug.Conn.send_resp(conn, 204, "")
    end

    receiver =
      start_supervised!(
        {Bandit, plug: {plug, self()}, ip: :loopback, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(receiver)
    url = "http://127.0.0.1:#{port}/events"
    settings = %{"events" => %{"url" => url, "types" => ["wardrik.secret.stored"]}}

    secret = %{
      "owner" => "deployment",
      "name" => "EVENTS_SECRET",
      "purpose" => "signing_secret",
      "value" => "sealed"
    }

    assert {:error, "invalid_request", _why} =
             Client.run(
               context.client,
               "config.save",
               put_in(settings, ["events", "secret"], "leaked")
             )

    capture_log(fn ->
      assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.save", settings)
      await_restart(context)
    end)

    {:ok, %{"missing" => missing}} = Client.run(context.client, "health.check", %{})
    assert %{"restart" => false} = Enum.find(missing, &(&1["name"] == "EVENTS_SECRET"))

    assert {:ok, _saved} = Client.run(context.client, "secrets.put", secret)
    assert_receive {:events, body, [signature]}, 5_000
    assert signature == Wardrik.Notify.Webhook.sign("sealed", body)
    assert [%{"type" => "wardrik.secret.stored"}] = JSON.decode!(body)

    {:ok, %{"checks" => checks}} = Client.run(context.client, "health.check", %{})
    assert %{"status" => "ok"} = Enum.find(checks, &(&1["name"] == "events"))
  end

  test "saves where agents send their notifications, to targets that the deployment keeps",
       context do
    route = %{"to" => ["team"], "on" => ["failed", "finished"]}
    settings = %{"defaults" => %{"notify" => [route]}}

    assert {:error, "invalid_request", why} = Client.run(context.client, "config.save", settings)
    assert why =~ "no notify target team"

    secret = %{
      "owner" => "deployment",
      "name" => "TEAM_SECRET",
      "purpose" => "signing_secret",
      "value" => "sealed"
    }

    target = %{
      "owner" => "deployment",
      "name" => "team",
      "url" => "https://93.184.215.14/team",
      "secret" => %{"name" => "TEAM_SECRET"}
    }

    assert {:ok, _sealed} = Client.run(context.client, "secrets.put", secret)
    assert {:ok, _target} = Client.run(context.client, "notify_targets.put", target)

    capture_log(fn ->
      assert {:ok, %{"saved" => ^settings}} = Client.run(context.client, "config.save", settings)
      await_restart(context)
    end)

    {:ok, wardrik} = Wardrik.Instance.fetch(context.wardrik)
    assert wardrik.defaults["notify"] == [route]
    assert wardrik.defaults["model"] == model()

    write(context, "agents/aide.md", "---\ndescription: Helps.\n---\nHelp.\n")
    {:ok, %{"checks" => checks}} = Client.run(context.client, "health.check", %{})
    assert [%{"status" => "ok"}] = Enum.filter(checks, &(&1["name"] == "agents"))
  end

  test "leaves the keys in config.yaml's media out of what it returns", context do
    path = Path.join(context.root, "media")
    dirs = %{WardrikDaemon.Dirs.new(context.env) | config: path}
    File.mkdir_p!(path)

    path
    |> Path.join("config.yaml")
    |> File.write!("media: {url: https://m.test, token: leaked}\n")

    editor = %ConfigEditor{
      wardrik: context.wardrik,
      store: context.daemon_store,
      dirs: dirs,
      read_config: &WardrikDaemon.Config.read(dirs, %{}, nil, &1)
    }

    schema = WardrikDaemon.Operations.get("config.save").input
    assert {:ok, %{"config" => config}} = ConfigEditor.read(editor, schema)
    assert config == %{"media" => %{"url" => "https://m.test"}}
  end

  test "the Settings page has a field for every setting that can be saved", context do
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.secret})
    {:ok, view, _html} = live(conn, "/web/settings")

    paths =
      WardrikWeb.DeploymentForm.new(WardrikDaemon.Operations.get("config.save").input).paths

    for {field, _path} <- paths,
        do: assert(has_element?(view, "#settings-form code", field), "no field for #{field}")
  end
end
