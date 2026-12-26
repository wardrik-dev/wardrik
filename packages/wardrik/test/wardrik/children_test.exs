defmodule Wardrik.ChildrenTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik, only: [seal: 4]

  alias Wardrik.Vault.Lookup

  test "keeps agents in memory unless told where", %{test: test} do
    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"own #{test}"},
        name: :"own #{test}"
      )

    start_supervised!({Wardrik, wardrik}, id: :own)

    assert %Wardrik{store: %Wardrik.Store{adapter: Wardrik.Store.ETS}} = wardrik

    assert {:ok, _agent} =
             Wardrik.start_agent(wardrik,
               agent_id: "acme/triage",
               model: "anthropic:claude-haiku-4-5"
             )
  end

  @tag :tmp_dir
  test "keeps agents on disk in a directory", %{test: test, tmp_dir: tmp_dir} do
    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"disk #{test}"},
        name: :"disk #{test}",
        store: {Wardrik.Store.EKV, data_dir: tmp_dir}
      )

    start_supervised!({Wardrik, wardrik}, id: :disk)

    assert %Wardrik{store: %Wardrik.Store{adapter: Wardrik.Store.EKV}} = wardrik

    assert {:ok, _agent} =
             Wardrik.start_agent(wardrik,
               agent_id: "acme/triage",
               model: "anthropic:claude-haiku-4-5"
             )
  end

  test "runs alongside a store the host runs", %{test: test} do
    store = Wardrik.Store.ETS.new(name: :"store #{test}")
    start_supervised!({Wardrik.Store, store}, id: :store)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"hosted #{test}"},
        name: :"hosted #{test}",
        store: store
      )

    start_supervised!({Wardrik, wardrik}, id: :hosted)

    assert {:ok, _agent} =
             Wardrik.start_agent(wardrik,
               agent_id: "acme/triage",
               model: "anthropic:claude-haiku-4-5"
             )
  end

  test "starts a store it's given built, where nothing else has", %{test: test} do
    store = Wardrik.Store.ETS.new(name: :"unstarted #{test}")

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"given #{test}"},
        name: :"given #{test}",
        store: store
      )

    start_supervised!({Wardrik, wardrik}, id: :given)

    assert {:ok, _vsn} = Wardrik.Store.put(store, "here", true)
  end

  test "hands its agents' limits and idle hibernation to the supervisor that runs them", %{
    test: test
  } do
    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"placed #{test}"},
        name: :"placed #{test}",
        agents: [max_per_node: 2, max_memory: 95, max_cpu: 1_000_000, hibernate_after: 1]
      )

    start_supervised!({Wardrik, wardrik}, id: :placed)

    agents =
      wardrik
      |> Wardrik.agents()
      |> Module.concat(Agents)

    assert %{total: %{limit: 2}} = DurableServer.Supervisor.current_capacity(agents)

    assert %{hibernate_after: 1_000, ets_table: table} =
             DurableServer.Supervisor.__get_config__(agents)

    assert [{:capacity_limits, %{max_cpu: 1_000_000, max_memory: 95}}] =
             :ets.lookup(table, :capacity_limits)

    for name <- ["acme/one", "acme/two"] do
      assert {:ok, _agent} =
               Wardrik.start_agent(wardrik, agent_id: name, model: "anthropic:claude-haiku-4-5")
    end

    assert %{total: %{current: 2, limit: 2}} = DurableServer.Supervisor.current_capacity(agents)
  end

  test "has an idle agent compact its memory after 15 seconds, and a node take no new agents above 85% of memory, unless set",
       %{test: test} do
    name = :"idle #{test}"

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, name},
        name: name
      )

    start_supervised!({Wardrik, wardrik}, id: :idle)

    agents =
      wardrik
      |> Wardrik.agents()
      |> Module.concat(Agents)

    assert %{hibernate_after: 15_000, ets_table: table} =
             DurableServer.Supervisor.__get_config__(agents)

    assert [{:capacity_limits, %{max_memory: 85}}] = :ets.lookup(table, :capacity_limits)
  end

  test "connects to the MCP servers it's given", %{test: test} do
    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"mcp #{test}"},
        name: :"mcp #{test}",
        mcp: [down: [transport: {:stdio, command: "no-such-mcp-server"}]]
      )

    start_supervised!({Wardrik, wardrik}, id: :mcp)

    mcp = Wardrik.mcp(wardrik)
    assert Process.whereis(mcp)

    assert Wardrik.MCP.tools(nil, name: mcp, servers: :down) == []
  end

  test "keeps no secret without keys to seal it with", %{test: test} do
    keyless = :"keyless #{test}"

    start_supervised!(
      {Wardrik,
       name: keyless,
       authorizer: {Wardrik.Test.Allow, []},
       resolver: {Wardrik.Test.Owned, keyless}},
      id: :keyless
    )

    assert {:error, :no_keys} = Lookup.fetch(keyless, owner: "acme", name: "HOOK")

    assert Lookup.list(keyless) == []

    refute Lookup.holds?(keyless, owner: "acme", name: "HOOK", kind: :secret)
  end

  defp linear(url),
    do: [
      linear: [
        transport:
          {:streamable_http,
           url: url, headers: %{"authorization" => {:secret, "LINEAR_TOKEN"}, "x-plain" => "kept"}}
      ]
    ]

  defp build_with_keys(test, mcp) do
    Wardrik.new(
      authorizer: {Wardrik.Test.Allow, []},
      resolver: {Wardrik.Test.Owned, :"keyed #{test}"},
      name: :"keyed #{test}",
      vault_keys: [Wardrik.Vault.generate_key()],
      mcp: mcp
    )
  end

  test "an MCP server it starts names the deployment's secrets in its headers, unread", %{
    test: test
  } do
    wardrik = build_with_keys(test, [])
    start_supervised!({Wardrik, wardrik}, id: :keyed)
    :ok = seal(wardrik, {"deployment", "LINEAR_TOKEN"}, "lin_123", :header)

    wardrik = %{wardrik | mcp: linear("https://mcp.linear.test/mcp")}

    %{start: {Wardrik.MCP, :start_link, [opts]}} = Wardrik.Children.mcp_spec(wardrik)
    assert [linear: server] = opts[:servers]
    assert server[:owner] == "deployment"
    assert {:streamable_http, transport} = server[:transport]

    assert transport[:headers] == %{
             "authorization" => {:secret, "LINEAR_TOKEN"},
             "x-plain" => "kept"
           }

    assert opts[:secret].("deployment", "LINEAR_TOKEN") == {:ok, "lin_123"}
  end

  test "an MCP server it starts reads the secret its headers name as it connects again", %{
    test: test
  } do
    wardrik = build_with_keys(test, linear(Wardrik.Test.Headers.start("/mcp")))
    start_supervised!({Wardrik, wardrik}, id: :keyed)

    :ok = seal(wardrik, {"deployment", "LINEAR_TOKEN"}, "Bearer lin_123", :header)
    assert_receive {:authorization, "/mcp", ["Bearer lin_123"]}, 5_000

    :ok = seal(wardrik, {"deployment", "LINEAR_TOKEN"}, "Bearer lin_456", :header)
    assert_receive {:authorization, "/mcp", ["Bearer lin_456"]}, 5_000

    :ok = seal(wardrik, {"acme", "LINEAR_TOKEN"}, "Bearer acme", :header)
    refute_receive {:authorization, "/mcp", ["Bearer acme"]}, 500
  end
end
