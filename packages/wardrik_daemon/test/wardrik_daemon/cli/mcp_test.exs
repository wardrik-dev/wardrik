defmodule WardrikDaemon.CLI.MCPTest do
  use WardrikDaemon.CLICase, async: true

  describe "mcp serve" do
    setup :start_daemon

    test "relays each message to the daemon's /mcp and writes each answer on a line", context do
      messages = [
        %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2025-06-18"}
        },
        %{"jsonrpc" => "2.0", "method" => "notifications/initialized"},
        %{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"},
        %{
          "jsonrpc" => "2.0",
          "id" => 3,
          "method" => "tools/call",
          "params" => %{"name" => "agents_list", "arguments" => %{}}
        }
      ]

      input = Enum.map_join(messages, &(JSON.encode!(&1) <> "\n\n"))

      assert {0, output} = wardrik(context, ~w(mcp serve), input)

      answers =
        output
        |> String.split("\n", trim: true)
        |> Enum.map(&JSON.decode!/1)
        |> Map.new(&{&1["id"], &1["result"]})

      assert map_size(answers) == 3
      assert answers[1]["serverInfo"]["name"] == "wardrik"
      assert Enum.any?(answers[2]["tools"], &(&1["name"] == "agent_ask"))
      assert %{"isError" => false, "structuredContent" => %{"agents" => agents}} = answers[3]
      assert [%{"description" => "Triages."}] = agents
    end
  end

  test "answers each request with how to start the daemon while it isn't running", context do
    input = ~s({"jsonrpc":"2.0","id":7,"method":"ping"}\n{"jsonrpc":"2.0","method":"x"}\n)

    assert {0, output} = wardrik(context, ~w(mcp serve), input)

    assert [%{"id" => 7, "error" => %{"code" => -32_000, "message" => message}}] =
             output
             |> String.split("\n", trim: true)
             |> Enum.map(&JSON.decode!/1)

    assert message =~ "Start it with `wardrik start`."
  end

  test "shows how to connect each MCP client it finds", context do
    bin = Path.join(context.root, "bin")
    File.mkdir_p!(bin)
    context = put_in(context.env["PATH"], bin)

    assert {0, output} = wardrik(context, ~w(mcp))
    assert output =~ "Found no MCP client here"
    assert output =~ "wardrik mcp serve"

    for program <- ["claude", "wardrik"] do
      path = Path.join(bin, program)
      File.write!(path, "#!/bin/sh\n")
      File.chmod!(path, 0o755)
    end

    wardrik = Path.join(bin, "wardrik")
    assert {0, output} = wardrik(context, ~w(mcp))
    assert output =~ "claude mcp add --scope user wardrik -- #{wardrik} mcp serve"

    assert {0, json} = wardrik(context, ~w(mcp --json))
    assert [%{"command" => "claude mcp add" <> _rest, "why" => _why}] = JSON.decode!(json)
  end
end
