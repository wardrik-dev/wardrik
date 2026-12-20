defmodule Wardrik.OwnerServersTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Wardrik.Test.Wardrik

  alias Wardrik.Authorizer.Request
  alias Wardrik.OAuth.Apps
  alias Wardrik.Operations.Servers
  alias Wardrik.Principal

  # Gives each agent of Ana the servers `Servers.list_reached/2` picks for her, or what the test says.
  defmodule Reach do
    @behaviour Wardrik.Resolver

    @impl Wardrik.Resolver
    def resolve(_request, %{name: name, servers: servers}) do
      wardrik = Wardrik.Instance.fetch!(name)
      ana = %Principal{id: "ana"}
      given = servers || Servers.list_reached(wardrik, ana)
      {:ok, %Wardrik.Resolved{principal: ana, servers: given}}
    end
  end

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    name = :"wardrik #{context.test}"

    # Anyone may use the deployment's servers, Ana acme's too, and nobody globex's.
    decide = fn
      %Request{action: "mcp_server.use", resource: {:mcp_server, "deployment"}} -> :ok
      %Request{action: "mcp_server.use", principal: %{id: "ana"}, resource: {_, "acme"}} -> :ok
      %Request{action: "mcp_server.use"} -> {:error, :forbidden}
      %Request{action: "mcp_server.trust", principal: %{id: "ana"}} -> {:error, :forbidden}
      _request -> :ok
    end

    oauth = if context[:oauth], do: [oauth: [page: "https://agents.test/oauth"]], else: []

    broker =
      if context[:broker],
        do: [
          broker: [url: "http://127.0.0.1:1/broker", secret: "secret", credentials: ["team-*"]]
        ],
        else: []

    wardrik =
      Wardrik.new(
        [
          authorizer: {Wardrik.Test.Authorizer, test: self(), decide: decide},
          resolver: {Reach, %{name: name, servers: Map.get(context, :servers)}},
          name: name,
          store: store,
          vault_keys: [Wardrik.Vault.generate_key()],
          egress: &Wardrik.Egress.any/1,
          mcp: [wiki: [transport: {:streamable_http, url: "http://127.0.0.1:1/wiki"}]]
        ] ++ oauth ++ broker
      )

    start_supervised!({Wardrik.Store, store})
    capture_log(fn -> start_supervised!({Wardrik, wardrik}) end)
    %{wardrik: wardrik, scope: owner(wardrik)}
  end

  defp add(scope, owner, name, url \\ nil) do
    input = %{
      "owner" => owner,
      "name" => name,
      "url" => url || "http://127.0.0.1:1/" <> name,
      "auth" => %{"none" => %{}}
    }

    put(scope, input)
  end

  defp get_server(wardrik, key) do
    wardrik
    |> Wardrik.mcp()
    |> Wardrik.MCP.Servers.all()
    |> Map.get(key)
  end

  defp put(scope, input) do
    capture_log(fn -> send(self(), {:added, Wardrik.run(scope, "servers.put", input)}) end)
    assert_received {:added, added}
    added
  end

  test "adds, replaces, lists and removes an owner's servers, and lists the deployment's", %{
    wardrik: wardrik,
    scope: scope
  } do
    assert {:ok, %{"server" => "crm", "connected" => true}} = add(scope, "acme", "crm")

    assert {:ok, %{"server" => "crm", "connected" => true}} =
             add(scope, "acme", "crm", "http://127.0.0.1:1/other")

    assert {:error, %Wardrik.Error{type: :conflict}} = add(scope, "deployment", "wiki")
    mcp = Wardrik.mcp(wardrik)
    servers = Wardrik.MCP.Servers.all(mcp)
    assert Map.has_key?(servers, "acme:crm")

    assert {:ok, [%Wardrik.MCPServer{name: "crm", url: "http://127.0.0.1:1/other"} = crm]} =
             Wardrik.Servers.list(scope, "acme")

    assert crm.settings == %{"url" => "http://127.0.0.1:1/other", "auth" => %{"none" => %{}}}

    assert {:ok, [%Wardrik.MCPServer{name: "wiki", source: :config}]} =
             Wardrik.Servers.list(scope, "deployment")

    assert {:error, %Wardrik.Error{type: :invalid_request}} =
             Wardrik.Servers.remove(scope, owner: "deployment", name: "wiki")

    assert {:ok, %Wardrik.MCPServer{name: "crm"}} =
             Wardrik.Servers.remove(scope, owner: "acme", name: "crm")

    remaining = Wardrik.MCP.Servers.all(mcp)
    refute Map.has_key?(remaining, "acme:crm")

    assert %{"events" => events} = run!(scope, "audit.list", %{})

    assert Enum.map(events, & &1["type"]) ==
             ~w(wardrik.server.added wardrik.server.added wardrik.server.removed)
  end

  test "saves how long a server's calls take, how much of a result the model gets, which calls ask and what each costs",
       %{wardrik: wardrik, scope: scope} do
    input = %{
      "owner" => "acme",
      "name" => "crm",
      "url" => "http://127.0.0.1:1/crm",
      "auth" => %{"none" => %{}},
      "timeout" => 5,
      "max_result_bytes" => 2048,
      "gated" => ["create_*"],
      "cost" => %{"usd" => 0.01}
    }

    assert {:ok, %{"server" => "crm"}} = put(scope, input)

    assert %Wardrik.MCP.Server{
             timeout: 5000,
             max_result_bytes: 2048,
             gated: ["create_*"],
             cost: [usd: 0.01]
           } = get_server(wardrik, "acme:crm")

    assert {:ok, [crm]} = Wardrik.Servers.list(scope, "acme")
    assert crm.settings == Map.drop(input, ["owner", "name"])
  end

  test "a server saved as trusted needs mcp_server.trust, and stops being trusted without it", %{
    wardrik: wardrik,
    scope: scope
  } do
    input = %{
      "owner" => "acme",
      "name" => "crm",
      "url" => "http://127.0.0.1:1/crm",
      "auth" => %{"none" => %{}}
    }

    trusted = Map.put(input, "trusted", true)
    ana = Wardrik.as(wardrik.name, "ana")

    assert {:error, %Wardrik.Error{type: :forbidden}} = Wardrik.run(ana, "servers.put", trusted)
    assert get_server(wardrik, "acme:crm") == nil

    assert {:ok, _saved} = put(scope, trusted)
    assert %{trusted: true} = get_server(wardrik, "acme:crm")
    assert {:ok, [%{settings: %{"trusted" => true}}]} = Wardrik.Servers.list(scope, "acme")

    assert {:ok, _saved} = put(ana, input)
    assert %{trusted: false} = get_server(wardrik, "acme:crm")

    assert %{"events" => events} = run!(scope, "audit.list", %{})

    assert [true] ==
             for(%{"data" => %{"server" => %{"trusted" => trusted}}} <- events, do: trusted)
  end

  test "keeps what a server was saved with, and recovers what it can from a version 1 record" do
    saved = %{
      "url" => "https://crm.test/mcp",
      "auth" => %{"secret" => %{"name" => "CRM_KEY"}},
      "only" => ["search"]
    }

    record = %{
      owner: "acme",
      name: "crm",
      url: "https://crm.test/mcp",
      auth: "secret",
      provider: nil,
      credential: nil,
      settings: saved
    }

    kept =
      record
      |> Servers.dump()
      |> JSON.encode!()
      |> JSON.decode!()

    assert {:ok, %{settings: ^saved}} = Servers.load(Servers.version(), kept)

    old = Map.drop(kept, ["settings"])
    assert {:ok, %{settings: %{"url" => "https://crm.test/mcp"} = secret}} = Servers.load(1, old)
    refute Map.has_key?(secret, "auth")

    assert {:ok, %{settings: %{"auth" => %{"none" => %{}}}}} =
             Servers.load(1, %{old | "auth" => "none"})

    named = %{old | "auth" => "oauth", "provider" => "linear", "credential" => "acme:linear"}

    assert {:ok, %{settings: %{"auth" => %{"oauth" => %{"provider" => "linear"}}}}} =
             Servers.load(1, named)
  end

  test "reaches an agent's own server, else one it may use, else the deployment's", %{
    wardrik: wardrik,
    scope: scope
  } do
    for {owner, name} <- [{"ana", "crm"}, {"acme", "crm"}, {"acme", "docs"}, {"globex", "notes"}],
        do: {:ok, _added} = add(scope, owner, name)

    assert Servers.list_reached(wardrik, %Principal{id: "ana"}) == %{
             "crm" => "ana:crm",
             "docs" => "acme:docs",
             "wiki" => "wiki"
           }

    assert Servers.list_reached(wardrik, %Principal{id: "bob"}) == %{"wiki" => "wiki"}

    {:ok, _agent} =
      Wardrik.Agent.define(scope, "acme/triage", model: "anthropic:claude-haiku-4-5")

    assert %{"servers" => [crm, docs, wiki]} =
             run!(scope, "agent.resolved", %{"agent" => "acme/triage"})

    assert %{"name" => "crm", "server" => "crm", "owner" => "ana"} = crm
    assert %{"name" => "docs", "server" => "docs", "owner" => "acme"} = docs
    assert %{"name" => "wiki", "server" => "wiki", "owner" => "deployment"} = wiki
  end

  test "signs in with a sealed header, an OAuth app the owner may use, or the server's own app",
       %{scope: scope} do
    server = fn name, auth ->
      %{"owner" => "acme", "name" => name, "url" => "http://127.0.0.1:1/" <> name, "auth" => auth}
    end

    run = fn input ->
      capture_log(fn -> send(self(), {:ran, Wardrik.run(scope, "servers.put", input)}) end)
      assert_received {:ran, ran}
      ran
    end

    secret = %{"secret" => %{"name" => "CRM_KEY"}}

    crm = server.("crm", secret)
    assert {:error, %Wardrik.Error{message: "acme holds no secret CRM_KEY" <> _}} = run.(crm)

    {:ok, nil} =
      Wardrik.run(scope, "secrets.put", %{
        "owner" => "acme",
        "name" => "CRM_KEY",
        "value" => "s3cret",
        "purpose" => "header"
      })

    assert {:ok, %{"connected" => true}} = run.(crm)

    issues = server.("issues", %{"oauth" => %{"provider" => "linear"}})
    assert {:error, %Wardrik.Error{type: :not_supported}} = run.(issues)
  end

  @tag :broker
  test "signs in with a credential the broker answers, and no other", %{
    wardrik: wardrik,
    scope: scope
  } do
    input = %{
      "owner" => "acme",
      "name" => "notes",
      "url" => "http://127.0.0.1:1/notes",
      "auth" => %{"broker" => %{"credential" => "team-notes"}}
    }

    assert {:ok, %{"server" => "notes", "connected" => true}} = put(scope, input)
    assert %{credential_name: "team-notes"} = get_server(wardrik, "acme:notes")
    assert {:ok, [%Wardrik.MCPServer{auth: :broker}]} = Wardrik.Servers.list(scope, "acme")

    other = put_in(input, ["auth", "broker", "credential"], "payroll")

    assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} = put(scope, other)
    assert message == "The deployment has no broker that answers payroll."
    assert %{credential_name: "team-notes"} = get_server(wardrik, "acme:notes")
  end

  test "refuses a broker's credential without a broker", %{scope: scope} do
    input = %{
      "owner" => "acme",
      "name" => "notes",
      "url" => "http://127.0.0.1:1/notes",
      "auth" => %{"broker" => %{"credential" => "team-notes"}}
    }

    assert {:error, %Wardrik.Error{type: :invalid_request}} = put(scope, input)
    assert {:ok, []} = Wardrik.Servers.list(scope, "acme")
  end

  @tag oauth: true
  test "signs in with an app the owner may use, or one made for the server while it uses it", %{
    scope: scope,
    wardrik: wardrik
  } do
    endpoints = %{
      "authorization_endpoint" => "https://auth.test/authorize",
      "token_endpoint" => "https://auth.test/token",
      "client_id" => "acme-client"
    }

    {:ok, _app} =
      Wardrik.run(
        scope,
        "providers.put",
        Map.merge(endpoints, %{"owner" => "acme", "name" => "linear"})
      )

    server = fn name, auth ->
      %{"owner" => "acme", "name" => name, "url" => "http://127.0.0.1:1/" <> name, "auth" => auth}
    end

    run = fn input ->
      capture_log(fn -> send(self(), {:ran, Wardrik.run(scope, "servers.put", input)}) end)
      assert_received {:ran, ran}
      ran
    end

    issues = server.("issues", %{"oauth" => %{"provider" => "linear"}})

    assert {:ok, %{"connected" => false, "authorization" => %{"url" => "https://auth.test" <> _}}} =
             run.(issues)

    other = server.("other", %{"oauth" => %{"provider" => "nope"}})
    assert {:error, %Wardrik.Error{message: "acme has no OAuth app nope."}} = run.(other)

    crm = server.("crm", %{"oauth" => endpoints})
    assert {:ok, %{"connected" => false}} = run.(crm)

    assert %{owner: "acme"} =
             Apps.choose(wardrik, %Principal{id: "acme"}, "server:crm")

    bad = server.("bad", %{"oauth" => Map.put(endpoints, "flow", "nope")})
    assert {:error, %Wardrik.Error{type: :invalid_request}} = run.(bad)

    assert {:ok, %{"connected" => false}} = run.(crm)

    assert %{owner: "acme"} =
             Apps.choose(wardrik, %Principal{id: "acme"}, "server:crm")

    unsigned = server.("crm", %{"none" => %{}})
    assert {:ok, %{"connected" => true}} = run.(unsigned)
    assert nil == Apps.choose(wardrik, %Principal{id: "acme"}, "server:crm")

    assert {:ok, %{"connected" => false}} = run.(crm)

    assert {:ok, _removed} =
             Wardrik.run(scope, "servers.remove", %{"owner" => "acme", "name" => "crm"})

    assert nil == Apps.choose(wardrik, %Principal{id: "acme"}, "server:crm")
  end

  @tag servers: %{"notes" => "globex:notes"}
  test "refuses an agent a server another owner keeps unless it may use it", %{scope: scope} do
    {:ok, _added} = add(scope, "globex", "notes")

    assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
             Wardrik.run(scope, "agent.define", %{
               "agent" => "acme/triage",
               "model" => "anthropic:claude-haiku-4-5"
             })

    assert message == "ana may not use globex's server notes."
  end
end
