defmodule WardrikDaemon.ConfigEditorTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2, init_test_session: 2]
  import Phoenix.LiveViewTest
  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.SavedConfig
  alias WardrikDaemon.Tokens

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
    {:ok, page, html} = live(conn, "/web/x/settings")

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
               "Wardrik is restarting"

      await_restart(context)
    end)

    {:ok, page, html} = live(conn, assert_patch(page))
    assert html =~ ~s(value="77")
    assert html =~ "Wardrik restarted"
    refute render_change(page, "change", %{"input" => %{}}) =~ "Wardrik restarted"
  end

  test "the Settings page reloads the files, and shows what doesn't read", context do
    conn = init_test_session(build_conn(), %{"wardrik_token" => context.secret})
    {:ok, page, _html} = live(conn, "/web/x/settings")
    assert render_click(page, "reload", %{}) =~ "Read the files again"

    write(context, "policies/broken.yaml", "budget: [\n")

    capture_log(fn ->
      assert render_click(page, "reload", %{}) =~ "kept config.yaml and policies/"
    end)
  end

  test "the Settings page says when someone may not read it", context do
    secret = create_token(context, "user:default/@ana")
    conn = init_test_session(build_conn(), %{"wardrik_token" => secret})
    {:ok, page, html} = live(conn, "/web/x/settings")

    assert html =~ "flash error"
    refute has_element?(page, "#settings-form")
  end
end
