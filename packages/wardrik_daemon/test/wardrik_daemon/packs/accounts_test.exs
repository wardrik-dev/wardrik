defmodule WardrikDaemon.Packs.AccountsTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Packs.Accounts
  alias WardrikDaemon.Packs.Step

  defp own(name, settings),
    do: %{"name" => name, "source" => "runtime", "settings" => Map.put(settings, "url", "u")}

  defp plan(server, servers, declared \\ []) do
    names = Enum.map(servers, & &1["name"]) ++ Enum.map(declared, &elem(&1, 0))

    Accounts.plan(%{"mail" => %{"server" => server}},
      owner: "acme",
      accounts: %{"mail" => names},
      servers: servers,
      declared: declared
    )
  end

  defp fetch_saved(%{steps: [%Step{operation: "servers.put", input: input}]}), do: input

  test "adds the slot's gated and except names to the server's own" do
    planned =
      plan(%{"gated" => ["SEND_*"], "except" => ["ADMIN_*"]}, [
        own("m", %{"gated" => ["DRAFT_*"]})
      ])

    assert %{"gated" => ["DRAFT_*", "SEND_*"], "except" => ["ADMIN_*"], "owner" => "acme"} =
             fetch_saved(planned)

    planned = plan(%{"except" => ["B"]}, [own("m", %{"except" => ["A"]})])
    assert %{"except" => ["A", "B"]} = fetch_saved(planned)
  end

  test "keeps a server that gates every tool, or each tool not marked read-only" do
    assert %{steps: [], missing: []} =
             plan(%{"gated" => ["SEND_*"]}, [own("m", %{"gated" => true})])

    assert %{steps: [], missing: []} = plan(%{"gated" => ["SEND_*"]}, [own("m", %{})])
  end

  test "gates every tool when the slot does, and the slot's names when the server gates none" do
    assert %{"gated" => true} =
             fetch_saved(plan(%{"gated" => true}, [own("m", %{"gated" => ["A"]})]))

    assert %{"gated" => ["A"]} =
             fetch_saved(plan(%{"gated" => ["A"]}, [own("m", %{"gated" => false})]))
  end

  test "keeps the tools both only lists name, and sets other settings the server lacks" do
    assert %{"only" => ["a"]} =
             fetch_saved(plan(%{"only" => ["a", "b"]}, [own("m", %{"only" => ["a", "c"]})]))

    assert %{"only" => ["a"]} = fetch_saved(plan(%{"only" => ["a"]}, [own("m", %{})]))
    assert %{"timeout" => 30} = fetch_saved(plan(%{"timeout" => 30}, [own("m", %{})]))
    assert %{steps: []} = plan(%{"timeout" => 30}, [own("m", %{"timeout" => 10})])
  end

  test "reports a server from config.yaml that lacks the settings, and one that doesn't exist" do
    declared = [{"search", [gated: ["SEND_*"], timeout: 5000]}]

    assert %{steps: [], missing: []} =
             plan(%{"gated" => ["SEND_*"], "timeout" => 9}, [], declared)

    assert %{
             missing: [
               "search (config.yaml's mcp.search needs cost: {\"usd\":1}; except: ADMIN_*)"
             ]
           } =
             plan(%{"except" => ["ADMIN_*"], "cost" => %{"usd" => 1}}, [], declared)

    assert %{missing: ["search (config.yaml's mcp.search needs color: \"red\")"]} =
             plan(%{"color" => "red"}, [], declared)

    assert %{missing: ["gone"]} =
             Accounts.plan(%{},
               owner: "acme",
               accounts: %{"mail" => ["gone"]},
               servers: [],
               declared: []
             )
  end
end
