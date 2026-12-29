defmodule Wardrik.Store.FormatsTest do
  use ExUnit.Case, async: true

  alias Wardrik.Definitions
  alias Wardrik.MCP.Server
  alias Wardrik.Notify.OwnedRoom
  alias Wardrik.Notify.OwnedWebhook
  alias Wardrik.Notify.Target
  alias Wardrik.OAuth.Apps
  alias Wardrik.Operations.NotifyTargets
  alias Wardrik.Operations.Servers
  alias Wardrik.Store.Format
  alias Wardrik.Triggers.Records
  alias Wardrik.Vault.Sealed
  alias Wardrik.Workspace.File

  defp round_trip(format, value), do: Format.decode(format, Format.encode(format, value))

  test "keeps an OAuth app's options as the fields it was added with" do
    app = %{
      owner: "acme",
      name: "linear",
      id: "abc",
      secret: "LINEAR_SECRET",
      opts: [
        issuer: "https://linear.app",
        client_id: "client",
        scopes: ["read"],
        client_auth: :basic,
        flow: :device,
        authorization_params: %{"prompt" => "consent"}
      ]
    }

    assert %{"fields" => %{"client_auth" => "basic", "flow" => "device"}} = Apps.dump(app)
    assert {:ok, loaded} = round_trip(Apps, app)
    assert %{loaded | opts: Enum.sort(loaded.opts)} == %{app | opts: Enum.sort(app.opts)}
  end

  test "keeps a server's record and a notify target as they were" do
    server = %{
      owner: "acme",
      name: "crm",
      url: "https://crm.example/mcp",
      auth: "oauth",
      provider: nil,
      credential: "acme:server:crm",
      settings: %{"url" => "https://crm.example/mcp", "auth" => %{"oauth" => %{}}}
    }

    webhook = {OwnedWebhook, url: "https://hooks.example/ops", owner: "acme"}
    room = {OwnedRoom, channel: "slack", room: "#ops", owner: "acme"}

    assert round_trip(Servers, server) == {:ok, server}

    for target <- [webhook, room], kept = %Target{owner: "acme", name: "ops", sender: target} do
      assert round_trip(NotifyTargets, kept) == {:ok, kept}
    end
  end

  test "keeps a sealed value's kind and bytes, and refuses a kind it doesn't know" do
    sealed =
      Sealed.seal("ghp_secret", key: :crypto.strong_rand_bytes(32), path: "p", kind: :header)

    assert round_trip(Sealed, sealed) == {:ok, sealed}

    assert {:error, _reason} =
             Sealed.load(1, %{Sealed.dump(sealed) | "kind" => "unheard_of"})
  end

  test "keeps a file's time to the microsecond" do
    file = %File{content: "Hi", by: "agt_1", at: DateTime.utc_now(), labels: ["outside"]}
    assert round_trip(File, file) == {:ok, file}
    assert round_trip(File, %File{content: "Hi"}) == {:ok, %File{content: "Hi"}}
  end

  test "keeps a server's options, with its transport and header secrets" do
    http = [
      transport:
        {:streamable_http,
         url: "https://crm.example/mcp",
         headers: %{
           "authorization" => ["Bearer ", {:secret, "CRM_KEY"}],
           "x-key" => {:secret, "K"}
         }},
      prefix: "crm",
      owner: "acme",
      only: ["search"],
      gated: true,
      cost: [usd: 0.001]
    ]

    stdio = [transport: {:stdio, command: "notes", args: ["--stdio"], env: %{"A" => "1"}}]

    assert %{"transport" => %{"type" => "streamable_http"}} = Server.dump(http)

    for opts <- [http, stdio] do
      assert {:ok, loaded} = round_trip(Server, opts)
      assert normalize(loaded) == normalize(opts)
    end

    assert {:error, _reason} = Server.load(1, %{"unheard_of" => true})
    assert {:error, _reason} = Server.load(1, %{"transport" => %{"type" => "carrier_pigeon"}})
  end

  test "reads a webhook's when, stored as conditions, as an expression" do
    old = %{"secret" => "${HOOK}", "when" => ["action = opened", "action = closed"]}
    expression = "event.action == 'opened' || event.action == 'closed'"

    definition = %{"model" => "m", "triggers" => [%{"name" => "hook", "webhook" => old}]}
    written = Format.encode(Format.JSON, definition)

    assert {:ok, %{"triggers" => [%{"webhook" => %{"when" => ^expression}}]}} =
             Format.decode(Definitions.Format, written)

    assert {:ok, %{"model" => "m"}} = Definitions.Format.load(1, %{"model" => "m"})

    record = %{"agent_id" => "agt_a", "trigger" => %{"name" => "hook", "webhook" => old}}

    assert {:ok, %{"trigger" => %{"webhook" => %{"when" => ^expression}}, "failures" => 0}} =
             Records.load(2, record)
  end

  test "drops the zone that version 4 saved on a single time with an offset" do
    instant = %{
      "name" => "once",
      "at" => "2026-12-27T02:20:00Z",
      "timezone" => "America/Los_Angeles"
    }

    local = %{instant | "at" => "2026-12-26T18:20"}

    assert {:ok, %{"trigger" => trigger}} = Records.load(4, %{"trigger" => instant})
    refute Map.has_key?(trigger, "timezone")

    assert {:ok, %{"trigger" => ^local}} = Records.load(4, %{"trigger" => local})
  end

  defp normalize(opts) do
    opts
    |> Enum.map(fn
      {:transport, {type, transport}} -> {:transport, {type, Enum.sort(transport)}}
      option -> option
    end)
    |> Enum.sort()
  end
end
