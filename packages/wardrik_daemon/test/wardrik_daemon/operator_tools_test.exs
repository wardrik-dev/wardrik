defmodule WardrikDaemon.OperatorToolsTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDaemon.Test

  alias WardrikDaemon.HelpTools

  setup :set_mimic_global

  setup context do
    context = dirs(context)

    write(context, "config.yaml", """
    org: acme
    http: {port: #{free_port()}}
    defaults: {model: #{model()}}
    allow_private_urls: true
    roles:
      workers:
        rules:
          - {verbs: [read, events], kinds: [agent]}
          - {verbs: [read, put, delete], kinds: [mcp_server, notify_target, provider, computer]}
          - {verbs: [read], kinds: [secret]}
      observer:
        rules:
          - {verbs: [nodes, runtime, audit, read, save], kinds: [deployment]}
          - {verbs: [read], kinds: [secret]}
    bindings:
      - {org: acme, role: workers, subjects: [agent:assistant]}
      - {org: deployment, role: observer, subjects: [agent:assistant]}
    """)

    write(
      context,
      "policies/sets.yaml",
      "allow: [notify_target_save, notify_target_remove, computer_save, config_save]\n"
    )

    write(context, "agents/assistant.md", """
    ---
    description: The assistant.
    tools: [settings, help, ops/read]
    policy: sets
    ---
    You run the deployment.
    """)

    write(context, "agents/builder.md", """
    ---
    tools: ["*"]
    tools_on_demand: false
    ---
    You build.
    """)

    start_daemon(context)
  end

  defp answers(responses) do
    {:ok, queue} = Agent.start_link(fn -> responses end)
    test = self()
    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)

    stub(ReqLLM, :stream_text, fn _model, messages, opts ->
      send(test, {:tools, Enum.map(opts[:tools], & &1.name)})
      send(test, {:sent, Enum.map_join(messages, "\n", &text/1)})
      {:ok, Agent.get_and_update(queue, fn [next | rest] -> {next, rest} end)}
    end)
  end

  defp text(%{content: content}) when is_list(content),
    do: Enum.map_join(content, &to_string(Map.get(&1, :text, "")))

  defp text(_message), do: ""

  defp calling(calls) do
    tool_calls =
      for {id, name, args} <- calls, do: ReqLLM.ToolCall.new(id, name, JSON.encode!(args))

    message = ReqLLM.Context.assistant("", tool_calls: tool_calls)
    %ReqLLM.Response{id: "resp", model: "test", context: nil, message: message}
  end

  defp answer(text),
    do: %ReqLLM.Response{
      id: "resp",
      model: "test",
      context: nil,
      message: ReqLLM.Context.assistant(text)
    }

  # What the tools answered, as the model was sent it after the calls.
  defp results do
    assert_received {:sent, _first}
    assert_received {:sent, after_calls}
    after_calls
  end

  test "lists and adds settings, and hands a person the place to seal a secret", context do
    aide = id(context, "acme", "assistant")

    answers([
      calling([
        {"c1", "settings_list", %{"kind" => "notify_targets"}},
        {"c2", "notify_target_save", %{"name" => "ops", "url" => "http://127.0.0.1:9/ops"}},
        {"c3", "secret_request", %{"name" => "GITHUB_TOKEN", "purpose" => "api_key"}},
        {"c4", "agent_runs", %{"agent" => aide}},
        {"c5", "deployment_nodes", %{}}
      ]),
      answer("Done.")
    ])

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Set up notices.")

    assert {:ok, %{"targets" => [%{"name" => "ops", "url" => "http://127.0.0.1:9/ops"}]}} =
             Wardrik.run(context.admin, "notify_targets.list", %{"owner" => "acme"})

    sent = results()
    assert sent =~ "notify_targets"
    assert sent =~ "/web/secrets?owner=acme"
    assert sent =~ ~s("secret")
    assert sent =~ "wardrik vault put GITHUB_TOKEN --for api_key --org acme"
    assert sent =~ "runs"
    assert sent =~ ~s("asleep")
  end

  test "removes a setting, and asks a person first unless the policy allows it", context do
    aide = id(context, "acme", "assistant")
    target = %{"owner" => "acme", "name" => "ops", "url" => "http://127.0.0.1:9/ops"}
    {:ok, _saved} = Wardrik.run(context.admin, "notify_targets.put", target)

    answers([
      calling([{"c1", "notify_target_remove", %{"name" => "ops"}}]),
      calling([{"c2", "server_remove", %{"name" => "github"}}])
    ])

    :ok =
      context.wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.events()
      |> Wardrik.EventLog.subscribe(:all)

    {:ok, _asked} =
      Wardrik.run(context.admin, "agent.ask", %{"agent" => aide, "content" => "Tidy up."})

    assert %{"data" => %{"interrupts" => [interrupt]}} = until("wardrik.run.interrupted")
    assert %{"id" => "c2", "arguments" => %{"name" => "github"}} = interrupt

    assert {:ok, %{"targets" => []}} =
             Wardrik.run(context.admin, "notify_targets.list", %{"owner" => "acme"})
  end

  test "saves a computer, and gives its agents the tools", context do
    aide = id(context, "acme", "assistant")
    secrets = [%{"name" => "NPM_TOKEN", "key" => "NPM"}]

    answers([
      calling([
        {"c1", "computer_save", %{"name" => "app", "image" => "node:24"}},
        {"c2", "computer_save", %{"name" => "api", "image" => "node:24", "secrets" => secrets}},
        {"c3", "settings_list", %{"kind" => "computers"}}
      ]),
      answer("Done.")
    ])

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Set up a computer.")

    sent = results()
    assert sent =~ "acme holds no secret NPM sealed as an api_key."
    assert sent =~ "node:24"

    running = Wardrik.Instance.fetch!(context.admin.wardrik)
    principal = %Wardrik.Principal{id: "acme"}
    assert %{"app" => _tools} = WardrikDaemon.OwnedComputers.list_reached(running, principal)
  end

  test "reads and saves the deployment's settings", context do
    aide = id(context, "acme", "assistant")
    ref = :telemetry_test.attach_event_handlers(self(), [[:wardrik_daemon, :started]])
    settings = %{"media" => %{"url" => "https://media.acme.test/uploads"}}

    answers([
      calling([{"c1", "config_read", %{}}]),
      calling([{"c2", "config_save", settings}]),
      answer("Done."),
      answer("Done.")
    ])

    ExUnit.CaptureLog.capture_log(fn ->
      {:ok, _turn} = Wardrik.Agent.ask(context.admin, aide, "Keep shared files in our service.")
      assert_receive {[:wardrik_daemon, :started], ^ref, _measurements, _metadata}, 20_000
    end)

    assert WardrikDaemon.SavedConfig.read(context.daemon_store) == settings
  end

  test "an awake agent with every tool gets a saved computer, and loses a removed one", context do
    builder = id(context, "acme", "builder")
    answers([answer("One."), answer("Two."), answer("Three.")])

    daemon = %{
      wardrik: context.wardrik,
      store: context.daemon_store,
      config: %WardrikDaemon.Config{}
    }

    operations = WardrikDaemon.Operations.new(daemon, context.admin)
    named = %{"owner" => "acme", "name" => "box"}

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, builder, "Start.")
    assert_received {:tools, tools}
    refute "box__run" in tools

    {:ok, _saved} =
      WardrikDaemon.OwnedComputers.put(operations, Map.put(named, "image", "node:24"))

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, builder, "Again.")
    assert_received {:tools, tools}
    assert "box__run" in tools

    {:ok, _removed} = WardrikDaemon.OwnedComputers.remove(operations, named)
    {:ok, _reply} = Wardrik.Agent.reply(context.admin, builder, "And again.")
    assert_received {:tools, tools}
    refute "box__run" in tools
  end

  test "opens the settings tools together when it needs them", context do
    aide = id(context, "acme", "assistant")
    answers([calling([{"c1", "tools_open", %{"names" => ["settings"]}}]), answer("Done.")])

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Add a server.")

    assert_received {:tools, before}
    assert "tools_open" in before and "docs_search" in before
    refute "server_save" in before
    assert_received {:tools, opened}

    settings =
      ~w(api_save computer_save oauth_app_save notify_target_save server_save settings_list secret_request)

    assert settings -- opened == []
  end

  test "can't add what its role doesn't reach, or see a secret's value", context do
    aide = id(context, "acme", "assistant")

    answers([
      calling([
        {"c1", "notify_target_save",
         %{"owner" => "deployment", "name" => "ops", "url" => "http://127.0.0.1:9/ops"}},
        {"c2", "settings_list", %{"kind" => "secrets"}}
      ]),
      answer("Done.")
    ])

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Set up notices.")

    assert {:ok, %{"targets" => []}} =
             Wardrik.run(context.admin, "notify_targets.list", %{"owner" => "deployment"})

    sent = results()
    assert sent =~ "You may not do this to the notify targets of deployment."
    assert sent =~ "secrets"
  end

  test "lists the deployment's secrets by name, never by value", context do
    aide = id(context, "acme", "assistant")

    {:ok, nil} =
      Wardrik.run(context.admin, "secrets.put", %{
        "owner" => "deployment",
        "name" => "BRAVE_API_KEY",
        "value" => "bsk",
        "purpose" => "api_key"
      })

    answers([
      calling([{"c1", "settings_list", %{"kind" => "secrets", "owner" => "deployment"}}]),
      answer("Done.")
    ])

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Is there a Brave key?")

    sent = results()
    assert sent =~ "BRAVE_API_KEY"
    assert sent =~ "api_key"
    refute sent =~ "bsk"
  end

  describe "help" do
    defp tools do
      context = %Wardrik.Context{agent_id: "x", principal: nil}
      docs = docs()
      daemon = daemon()
      daemon = Map.put(daemon, :docs, docs)

      for tool <- HelpTools.tools(context, daemon: daemon),
          into: %{},
          do: {tool.name, tool}
    end

    defp call(tool, args), do: tool.run.(args, nil)

    test "says where this deployment keeps things", context do
      assert {:ok, about} = call(tools()["wardrik_about"], %{})
      assert about["config_file"] == Path.join(context.env["WARDRIK_CONFIG_DIR"], "config.yaml")
      assert about["agent_files"] == Path.join(context.env["WARDRIK_CONFIG_DIR"], "agents")
      assert about["org"] == "acme"
      assert about["name"] == "Wardrik"
      assert about["dashboard"] =~ "/web"
    end

    test "finds and reads the documentation, and says what's wrong in words" do
      tools = tools()

      assert {:ok, %{"pages" => [%{"title" => "Triggers", "url" => url} | _rest]}} =
               call(tools["docs_search"], %{"query" => "What are triggers?"})

      assert {:ok, %{"markdown" => "A trigger starts a run." <> _rest}} =
               call(tools["docs_read"], %{"url" => url})

      assert {:error, "There's no page https://nowhere/." <> _rest} =
               call(tools["docs_read"], %{"url" => "https://nowhere/"})
    end

    test "web_search says how to give it a key while it has none" do
      brave = WardrikDaemon.Capabilities.brave(daemon().wardrik)
      [tool] = WardrikBrave.tools(nil, brave: brave)
      assert tool.description =~ "wardrik vault put BRAVE_API_KEY --for api_key"
    end

    test "runs the doctor's checks" do
      assert {:ok, %{"checks" => checks}} = call(tools()["wardrik_doctor"], %{})

      assert %{"status" => "ok", "check" => "config"} =
               Enum.find(checks, &(&1["check"] == "config"))
    end
  end

  defp daemon, do: WardrikDaemon.Web.Endpoint.config(:daemon)

  defp until(type) do
    receive do
      {Wardrik.EventLog, _log, %{"type" => ^type} = event} -> event
      {Wardrik.EventLog, _log, _event} -> until(type)
    after
      5_000 -> flunk("No #{type} came.")
    end
  end
end
