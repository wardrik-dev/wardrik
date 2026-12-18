defmodule WardrikDaemon.OwnedAPIsTest do
  use ExUnit.Case, async: false

  import WardrikDaemon.Test

  alias Wardrik.Principal
  alias Wardrik.Resolver.Request
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias Wardrik.Vault.Secret
  alias WardrikDaemon.Client
  alias WardrikDaemon.Config
  alias WardrikDaemon.Tokens

  setup context do
    context = dirs(context)
    port = free_port()
    notes = free_port()

    start_supervised!(
      {Bandit, plug: {WardrikDaemon.Test.Notes, self()}, port: notes, ip: {127, 0, 0, 1}}
    )

    notes_url = "http://127.0.0.1:#{notes}"

    write(context, "config.yaml", """
    org: payments
    orgs: {growth: {}}
    allow_private_urls: true
    http: {port: #{port}}
    defaults: {model: #{model()}}
    oauth:
      providers:
        github:
          authorization_endpoint: https://github.test/authorize
          token_endpoint: https://github.test/token
          client_id: id
    rest:
      crm:
        openapi: #{notes_url}/openapi.json
        base_url: #{notes_url}
        auth: {token: {key: CRM}}
    roles:
      saver: {rules: [{verbs: [put, read], kinds: [api]}]}
    bindings:
      - {org: payments, role: operator, subjects: [user:payments/@ana]}
      - {org: payments, role: saver, subjects: [user:payments/@bo]}
    """)

    context = start_daemon(context)
    assert_receive :described
    running = Wardrik.Instance.fetch!(context.wardrik)
    Map.merge(context, %{url: "http://127.0.0.1:#{port}", notes: notes_url, running: running})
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

  defp save(context, client, owner, input) do
    input =
      Map.merge(
        %{
          "owner" => owner,
          "name" => "notes",
          "openapi" => context.notes <> "/openapi.json",
          "base_url" => context.notes
        },
        input
      )

    Client.run(client, "apis.put", input)
  end

  defp list(client, owner), do: Client.run(client, "apis.list", %{"owner" => owner})

  defp remove(client, owner, name),
    do: Client.run(client, "apis.remove", %{"owner" => owner, "name" => name})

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
    {module, opts} = resolve(context, agent)["notes"]
    module.tools(agent_context, opts)
  end

  defp list_notes(context, agent) do
    tools = build_tools(context, agent)
    call = %ToolCall{id: "call_1", name: "notes__notes_list", arguments: %{}}
    id = ensure_record(context, agent)
    Tool.call(tools, call, Wardrik.Context.new(agent_id: id, step: {:tool_call, call}))
  end

  defp list_cached(context) do
    rest = WardrikDaemon.Rest.name(context.wardrik)

    for {{Wardrik.ToolCache, {^rest, {_name, %Config.Rest{}}} = key}, _api} <-
          :persistent_term.get(),
        do: key
  end

  defp create_agent(client, owner, name, tools) do
    input = %{"owner" => owner, "name" => name, "model" => model(), "tools" => tools}
    Client.run(client, "agents.create", input)
  end

  test "an agent gets its owner's API of each name, else its org's, and calls it with the owner's key",
       context do
    admin = client(context, "user:admin")
    auth = [%{"scheme" => "token", "key" => "NOTES"}]
    seal(context, "payments", "NOTES", "org-key")
    seal(context, "payments/@ana", "NOTES", "ana-key")

    {:ok, _saved} = save(context, admin, "payments", %{"auth" => auth})
    assert_receive :described

    {:ok, _saved} =
      save(context, admin, "payments/@ana", %{"auth" => auth, "only" => ["notes_*"]})

    assert_receive :described

    assert {:ok, [%{"text" => "Hi."}]} = list_notes(context, "payments/@ana/notes")
    assert_receive {:called, ["Bearer ana-key"]}
    assert {:ok, [%{"text" => "Hi."}]} = list_notes(context, "payments/@bo/notes")
    assert_receive {:called, ["Bearer org-key"]}
    assert resolve(context, "growth/leads") == %{}
    refute_received :described
  end

  test "keeps one copy of a description that owners save alike, and reads it again where it's gone",
       context do
    admin = client(context, "user:admin")
    seal(context, "payments", "NOTES", "org-key")
    seal(context, "payments/@ana", "NOTES", "ana-key")
    auth = [%{"scheme" => "token", "key" => "NOTES"}]

    {:ok, _saved} = save(context, admin, "payments", %{"auth" => auth})
    {:ok, _saved} = save(context, admin, "payments/@ana", %{"auth" => auth})
    assert_receive :described
    assert_receive :described

    assert [key] = list_cached(context)
    :ok = Wardrik.ToolCache.delete(key)
    assert [_tool] = build_tools(context, "payments/@ana/notes")
    assert [_tool] = build_tools(context, "payments/@bo/notes")
    assert_receive :described
    refute_received :described
  end

  test "refuses an API whose description doesn't read, or that names what the owner lacks",
       context do
    admin = client(context, "user:admin")

    for {input, why} <- [
          {%{"openapi" => context.notes <> "/missing.json"}, "notes isn't saved: "},
          {%{"openapi" => "notes.json"}, "A file path works only in config.yaml"},
          {%{"auth" => [%{"scheme" => "token", "key" => "NOTES"}]},
           "payments holds no secret NOTES"},
          {%{"auth" => [%{"scheme" => "token", "credential" => "gitlab"}]},
           "payments has no OAuth app gitlab"},
          {%{"auth" => [%{"scheme" => "other", "credential" => "github"}]}, "other"},
          {%{"headers" => [%{"name" => "X", "value" => "a"}, %{"name" => "X", "value" => "b"}]},
           "headers names X more than once"}
        ] do
      assert {:error, "invalid_request", message} = save(context, admin, "payments", input)
      assert message =~ why
    end

    assert {:ok, %{"apis" => []}} = list(admin, "payments")
  end

  test "an agent that uses an API keeps it from being removed", context do
    admin = client(context, "user:admin")
    seal(context, "payments", "NOTES", "org-key")
    auth = [%{"scheme" => "token", "key" => "NOTES"}]
    {:ok, %{"agents" => []}} = save(context, admin, "payments", %{})
    {:ok, %{"id" => id}} = create_agent(admin, "payments", "reader", ["notes"])

    assert {:ok, %{"agents" => [%{"id" => ^id, "name" => "reader"}]}} =
             save(context, admin, "payments", %{"only" => ["notes_list"], "auth" => auth})

    assert {:error, "conflict", message} = remove(admin, "payments", "notes")
    assert message == "These agents use notes: reader. Remove notes from their tools first."

    {:ok, _removed} = Client.run(admin, "agent.forget", %{"agent" => id})

    assert {:ok, %{"name" => "notes", "only" => ["notes_list"]}} =
             remove(admin, "payments", "notes")

    assert {:ok, %{"apis" => []}} = list(admin, "payments")
    assert {:error, "not_found", _message} = remove(admin, "payments", "notes")

    assert list_cached(context) == []
  end

  test "lists config.yaml's APIs as the deployment's, and leaves them to the file", context do
    admin = client(context, "user:admin")
    crm = context.notes <> "/openapi.json"

    assert {:ok, %{"apis" => [%{"name" => "crm", "source" => "config", "openapi" => ^crm}]}} =
             list(admin, "deployment")

    for name <- ["crm", "files", "web_search"] do
      assert {:error, "conflict", message} = save(context, admin, "payments", %{"name" => name})
      assert message =~ "Use another name, such as #{name}-2."
    end

    assert {:error, "invalid_request", message} = remove(admin, "deployment", "crm")
    assert message =~ "config.yaml"
  end

  test "a role decides who saves and removes an org's APIs", context do
    admin = client(context, "user:admin")
    bo = client(context, "user:payments/@bo")

    assert {:ok, _saved} = save(context, bo, "payments", %{})
    assert {:error, "forbidden", _message} = remove(bo, "payments", "notes")
    assert {:ok, _saved} = save(context, bo, "payments/@bo", %{})
    assert {:ok, _removed} = remove(bo, "payments/@bo", "notes")

    for owner <- ["growth", "deployment"] do
      assert {:error, "not_found", _message} = list(bo, owner)
      assert {:error, "not_found", _message} = save(context, bo, owner, %{})
    end

    assert {:ok, %{"events" => events}} = Client.run(admin, "audit.list", %{})
    types = Enum.map(events, & &1["type"])
    assert "wardrik.api.saved" in types
    assert "wardrik.api.removed" in types
  end
end
