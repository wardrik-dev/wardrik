defmodule WardrikDaemon.Packs.AccountsTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Packs.Accounts
  alias WardrikDaemon.Packs.Step

  defp own(name, settings, owner \\ "acme"),
    do: %{
      "name" => name,
      "owner" => owner,
      "source" => "runtime",
      "settings" => Map.put(settings, "url", "u")
    }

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

    assert %{steps: [], missing: []} = plan(%{"gated" => false}, [own("m", %{"gated" => ["A"]})])
  end

  test "never changes only, trusted or any other setting of a server" do
    server = own("m", %{"only" => ["a", "c"], "trusted" => false, "gated" => ["A"]})

    assert %{"only" => ["a", "c"], "trusted" => false, "gated" => ["A", "B"]} =
             fetch_saved(plan(%{"gated" => ["B"], "only" => ["a"], "trusted" => true}, [server]))

    assert %{steps: [], missing: []} = plan(%{"trusted" => true, "timeout" => 30}, [server])
  end

  test "adds the names of every account that uses the server" do
    planned =
      Accounts.plan(
        %{
          "read" => %{"server" => %{"except" => ["A"]}},
          "send" => %{"server" => %{"gated" => ["S"]}}
        },
        owner: "acme",
        accounts: %{"read" => ["m"], "send" => ["m"]},
        servers: [own("m", %{"gated" => []})],
        declared: []
      )

    assert %{"gated" => ["S"], "except" => ["A"]} = fetch_saved(planned)
  end

  test "holds back the names another owner's server lacks, and never saves it" do
    shared = own("m", %{"except" => ["A"], "gated" => ["S"]}, "deployment")

    assert %{
             steps: [],
             missing: [],
             held: %{
               "m" => %{
                 except: ["B"],
                 gated: ["T"],
                 why: "m (deployment's server needs except: A, B; gated: S, T)"
               }
             }
           } = plan(%{"except" => ["B"], "gated" => ["T"]}, [shared])

    assert %{steps: [], missing: [], held: held} =
             plan(%{"except" => ["A"], "gated" => ["S"]}, [shared])

    assert held == %{}
  end

  test "holds back what a server from config.yaml lacks, and reports one that doesn't exist" do
    declared = [{"search", [gated: ["SEND_*"], timeout: 5000]}]

    assert %{steps: [], missing: [], held: held} =
             plan(%{"gated" => ["SEND_*"], "timeout" => 9}, [], declared)

    assert held == %{}

    assert %{
             missing: [],
             held: %{
               "search" => %{
                 except: ["ADMIN_*"],
                 gated: ["DEL_*"],
                 why:
                   "search (config.yaml's mcp.search needs except: ADMIN_*; gated: SEND_*, DEL_*)"
               }
             }
           } =
             plan(%{"except" => ["ADMIN_*"], "gated" => ["DEL_*"]}, [], declared)

    assert %{missing: ["gone"]} =
             Accounts.plan(%{},
               owner: "acme",
               accounts: %{"mail" => ["gone"]},
               servers: [],
               declared: []
             )
  end
end
