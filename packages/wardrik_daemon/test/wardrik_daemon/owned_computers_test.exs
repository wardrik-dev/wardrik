defmodule WardrikDaemon.OwnedComputersTest do
  use ExUnit.Case, async: false

  import WardrikDaemon.Test

  alias Wardrik.Principal
  alias Wardrik.Resolver.Request
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias Wardrik.Vault.Secret
  alias WardrikDaemon.Client
  alias WardrikDaemon.Tokens

  defmodule Sprites do
    @moduledoc "Tells the test the token of each request, and refuses it."
    @behaviour Plug

    @impl Plug
    def init(test), do: test

    @impl Plug
    def call(conn, test) do
      send(test, {:asked, Plug.Conn.get_req_header(conn, "authorization")})

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(401, ~s({"error": "Bad token."}))
    end
  end

  setup context do
    context = dirs(context)
    port = free_port()
    sprites = free_port()
    start_supervised!({Bandit, plug: {Sprites, self()}, port: sprites, ip: {127, 0, 0, 1}})

    write(context, "config.yaml", """
    org: payments
    orgs: {growth: {}}
    allow_private_urls: true
    http: {port: #{port}}
    defaults: {model: #{model()}}
    sprites: {base_url: "http://127.0.0.1:#{sprites}"}
    oauth:
      providers:
        github:
          authorization_endpoint: https://github.test/authorize
          token_endpoint: https://github.test/token
          client_id: id
    computers:
      app: {image: "node:24", secrets: {GH_TOKEN: {credential: github}}}
    roles:
      saver: {rules: [{verbs: [put, read], kinds: [computer]}]}
    bindings:
      - {org: payments, role: operator, subjects: [user:payments/@ana]}
      - {org: payments, role: saver, subjects: [user:payments/@bo]}
    """)

    context = start_daemon(context)
    running = Wardrik.Instance.fetch!(context.wardrik)
    Map.merge(context, %{url: "http://127.0.0.1:#{port}", running: running})
  end

  defp client(context, subject) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    %Client{url: context.url, secret: secret}
  end

  defp save(client, owner, input) do
    input = Map.merge(%{"owner" => owner, "name" => "api", "image" => "node:24"}, input)
    Client.run(client, "computers.put", input)
  end

  defp list(client, owner), do: Client.run(client, "computers.list", %{"owner" => owner})

  defp prepare(client, owner, name),
    do: Client.run(client, "computers.prepare", %{"owner" => owner, "name" => name})

  defp remove(client, owner, name),
    do: Client.run(client, "computers.remove", %{"owner" => owner, "name" => name})

  defp seal(context, owner, name, value) do
    secret = %Secret{principal: %Principal{id: owner}, name: name, value: value}
    vault = Wardrik.vault(context.running)
    {:ok, _vsn} = Wardrik.Vault.put(vault, secret, kind: :api_key)
  end

  defp resolve(context, agent) do
    request = %Request{agent: ensure_record(context, agent)}
    {:ok, resolved} = Wardrik.Resolver.resolve(context.running, request)
    resolved.capabilities
  end

  defp build_tools(context, agent) do
    agent_context = Wardrik.Context.new(agent_id: ensure_record(context, agent))
    {module, opts} = resolve(context, agent)["api"]
    module.tools(agent_context, opts)
  end

  defp run_command(context, id) do
    tools = build_tools(context, "payments/triage")
    args = %{"command" => "true", "work" => "fix"}
    call = %ToolCall{id: id, name: "api__run", arguments: args}
    agent = ensure_record(context, "payments/triage")
    Tool.call(tools, call, Wardrik.Context.new(agent_id: agent, step: {:tool_call, call}))
  end

  defp create_agent(client, owner, name, tools) do
    input = %{"owner" => owner, "name" => name, "model" => model(), "tools" => tools}
    Client.run(client, "agents.create", input)
  end

  test "an agent gets its owner's computer of each name, else its org's", context do
    admin = client(context, "user:admin")
    {:ok, _saved} = save(admin, "payments", %{"image" => "node:22"})
    {:ok, _saved} = save(admin, "payments/@ana", %{"image" => "node:24"})

    assert {_module, %{template: %{image: "node:24"}}} =
             resolve(context, "payments/@ana/notes")["api"]

    assert {_module, %{template: %{image: "node:22"}}} =
             resolve(context, "payments/@bo/notes")["api"]

    assert resolve(context, "growth/leads") == %{}

    tools = build_tools(context, "payments/triage")
    assert Enum.map(tools, & &1.name) == ~w(api__run api__write api__view api__serve api__delete)
  end

  test "an agent that uses a computer keeps it from being removed", context do
    admin = client(context, "user:admin")

    assert {:error, "invalid_request", _message} =
             create_agent(admin, "payments", "builder", ["api"])

    {:ok, %{"agents" => []}} = save(admin, "payments", %{})
    {:ok, %{"id" => id}} = create_agent(admin, "payments", "builder", ["api"])

    assert {:ok, %{"agents" => [%{"id" => ^id, "name" => "builder"}]}} =
             save(admin, "payments", %{"cpus" => 4})

    assert {:error, "conflict", message} = remove(admin, "payments", "api")
    assert message == "These agents use api: builder. Remove api from their tools first."

    {:ok, _removed} = Client.run(admin, "agent.forget", %{"agent" => id})
    assert {:ok, %{"name" => "api", "cpus" => 4}} = remove(admin, "payments", "api")
    assert {:ok, %{"computers" => []}} = list(admin, "payments")
    assert {:error, "not_found", _message} = remove(admin, "payments", "api")
  end

  test "lists config.yaml's computers as the deployment's, and leaves them to the file",
       context do
    admin = client(context, "user:admin")

    assert {:ok, %{"computers" => [linux, app]}} = list(admin, "deployment")

    assert %{"name" => "linux", "source" => "config", "directory" => "/home/sprite/workspace"} =
             linux

    assert %{"name" => "app", "source" => "config", "image" => "node:24", "network" => "open"} =
             app

    assert app["secrets"] == [%{"name" => "GH_TOKEN", "credential" => "github"}]

    for name <- ["app", "linux", "files", "web_search"] do
      assert {:error, "conflict", message} = save(admin, "payments", %{"name" => name})
      assert message =~ "Use another name, such as #{name}-2."
    end

    assert {:error, "invalid_request", message} = remove(admin, "deployment", "app")
    assert message =~ "config.yaml"
  end

  test "gives commands its owner's keys, and an OAuth app's tokens", context do
    admin = client(context, "user:admin")

    secrets = [
      %{"name" => "NPM_TOKEN", "key" => "NPM"},
      %{"name" => "GH_TOKEN", "credential" => "github"}
    ]

    seal(context, "payments/@ana", "NPM", "ana-shh")
    assert {:error, "invalid_request", message} = save(admin, "payments", %{"secrets" => secrets})
    assert message == "payments holds no secret NPM sealed as an api_key."

    seal(context, "payments", "NPM", "org-shh")

    assert {:ok, %{"secrets" => ^secrets} = saved} =
             save(admin, "payments", %{"secrets" => secrets})

    refute JSON.encode!(saved) =~ "shh"

    {_module, %{template: template}} = resolve(context, "payments/@ana/notes")["api"]
    assert {:key, "NPM", {module, opts}} = template.secrets["NPM_TOKEN"]
    request = %Wardrik.Keys.Request{name: "NPM", principal: %Principal{id: "payments/@ana"}}
    assert module.fetch(request, opts) == {:ok, "org-shh"}

    reference = Wardrik.OAuth.Apps.reference(%{owner: "deployment", name: "github"})
    assert template.secrets["GH_TOKEN"] == {:credential, reference}

    for {secrets, why} <- [
          {[%{"name" => "T", "credential" => "gitlab"}], "payments has no OAuth app gitlab"},
          {[%{"name" => "T", "key" => "NPM"}, %{"name" => "T", "credential" => "github"}],
           "secrets names T more than once"}
        ] do
      assert {:error, "invalid_request", message} =
               save(admin, "payments", %{"secrets" => secrets})

      assert message =~ why
    end
  end

  test "reads the deployment's SPRITES_TOKEN for each call", context do
    admin = client(context, "user:admin")
    {:ok, _saved} = save(admin, "payments", %{})
    assert {:error, message} = run_command(context, "call_1")
    assert message =~ "there's no SPRITES_TOKEN"
    refute_received {:asked, _token}

    seal(context, "deployment", "SPRITES_TOKEN", "t0k")
    assert {:error, _refused} = run_command(context, "call_2")
    assert_received {:asked, ["Bearer t0k"]}
  end

  test "prepares a saved computer or one in config.yaml, as one who may save it", context do
    admin = client(context, "user:admin")
    bo = client(context, "user:payments/@bo")
    {:ok, _saved} = save(admin, "payments", %{"setup" => ["npm i -g pnpm"]})

    assert {:error, "unavailable", message} = prepare(bo, "payments", "api")
    assert message =~ "there's no SPRITES_TOKEN"
    assert {:error, "not_found", message} = prepare(bo, "payments", "web")
    assert message == "payments has no computer called web."
    assert {:error, "not_found", _message} = prepare(bo, "deployment", "app")

    seal(context, "deployment", "SPRITES_TOKEN", "t0k")

    for {owner, name} <- [{"payments", "api"}, {"deployment", "app"}, {"deployment", "linux"}] do
      assert {:error, "unavailable", _refused} = prepare(admin, owner, name)
      assert_received {:asked, ["Bearer t0k"]}
    end
  end

  test "a role decides who saves and removes an org's computers", context do
    admin = client(context, "user:admin")
    bo = client(context, "user:payments/@bo")

    assert {:ok, _saved} = save(bo, "payments", %{})
    assert {:error, "forbidden", _message} = remove(bo, "payments", "api")
    assert {:ok, _saved} = save(bo, "payments/@bo", %{})
    assert {:ok, _removed} = remove(bo, "payments/@bo", "api")

    for owner <- ["growth", "deployment"] do
      assert {:error, "not_found", _message} = list(bo, owner)
      assert {:error, "not_found", _message} = save(bo, owner, %{})
    end

    assert {:ok, %{"events" => events}} = Client.run(admin, "audit.list", %{})
    types = Enum.map(events, & &1["type"])
    assert "wardrik.computer.saved" in types
    assert "wardrik.computer.removed" in types
  end
end
