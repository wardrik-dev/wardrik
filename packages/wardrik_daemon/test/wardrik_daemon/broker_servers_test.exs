defmodule WardrikDaemon.BrokerServersTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import WardrikDaemon.Test

  alias WardrikDaemon.Agents
  alias WardrikDaemon.BrokerServers

  defmodule Lister do
    @moduledoc "Answers each request for servers with what its agent holds."
    @behaviour Plug

    @impl Plug
    def init(listing), do: listing

    @impl Plug
    def call(conn, listing) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"type" => "servers"} = JSON.decode!(body)
      answer = Agent.get(listing, & &1)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, JSON.encode!(answer))
    end
  end

  setup context do
    context = dirs(context)
    {:ok, listing} = Agent.start_link(fn -> %{error: "Nothing yet."} end)
    broker = free_port()

    start_supervised!(
      {Bandit, plug: {Lister, listing}, port: broker, ip: {127, 0, 0, 1}, startup_log: false}
    )

    write(context, "config.yaml", """
    allow_private_urls: true
    http: {port: #{free_port()}}
    defaults: {model: #{model()}}
    broker:
      url: http://127.0.0.1:#{broker}/credentials
      secret: whsec_c2VjcmV0IGZvciB0aGUgYnJva2VyJ3MgdGVzdHM=
      credentials: ["team-*"]
    mcp:
      search: {url: "http://127.0.0.1:1/search"}
    """)

    context = start_daemon(context)
    listing_answer = fn answer -> Agent.update(listing, fn _old -> answer end) end
    Map.merge(context, %{list: listing_answer})
  end

  defp scope(context), do: Agents.scope(wardrik: context.wardrik)

  defp list_saved(context) do
    {:ok, %{"servers" => servers}} =
      context
      |> scope()
      |> Wardrik.run("servers.list", %{"owner" => "deployment"})

    Map.new(servers, &{&1["name"], &1})
  end

  defp put_server(context, input) do
    {:ok, _added} =
      context
      |> scope()
      |> Wardrik.run("servers.put", Map.put(input, "owner", "deployment"))
  end

  defp sync(context), do: BrokerServers.sync(context.wardrik)

  test "saves the servers the broker lists, keeps a pack's names, and removes what it drops",
       context do
    context.list.(%{
      servers: %{
        "team-mail" => %{credential: "team-mail", url: "http://127.0.0.1:1/mail"},
        "cloud" => %{credential: "team-cloud", url: "http://127.0.0.1:1/cloud", trusted: true}
      },
      expires_in: 60
    })

    assert sync(context) == 60
    servers = list_saved(context)

    assert %{
             "url" => "http://127.0.0.1:1/mail",
             "auth" => "broker",
             "settings" => %{"auth" => %{"broker" => %{"credential" => "team-mail"}}}
           } = servers["team-mail"]

    assert %{"settings" => %{"trusted" => true}} = servers["cloud"]

    put_server(context, %{
      "name" => "team-mail",
      "url" => "http://127.0.0.1:1/mail",
      "auth" => %{"broker" => %{"credential" => "team-mail"}},
      "gated" => ["SEND_*"]
    })

    context.list.(%{
      servers: %{"team-mail" => %{credential: "team-mail", url: "http://127.0.0.1:1/mail-2"}}
    })

    assert sync(context) == 300
    servers = list_saved(context)

    assert %{"url" => "http://127.0.0.1:1/mail-2", "settings" => %{"gated" => ["SEND_*"]}} =
             servers["team-mail"]

    refute Map.has_key?(servers, "cloud")
  end

  test "leaves alone servers it doesn't keep, and changes nothing when the broker lists none",
       context do
    put_server(context, %{
      "name" => "notes",
      "url" => "http://127.0.0.1:1/notes",
      "auth" => %{"none" => %{}}
    })

    context.list.(%{
      servers: %{
        "notes" => %{credential: "team-notes", url: "http://127.0.0.1:1/other"},
        "search" => %{credential: "team-search"}
      }
    })

    log = capture_log(fn -> sync(context) end)
    assert log =~ "notes"
    assert log =~ "search"

    servers = list_saved(context)
    assert %{"url" => "http://127.0.0.1:1/notes", "auth" => "none"} = servers["notes"]
    assert %{"source" => "config"} = servers["search"]

    context.list.(%{error: "This broker lists no servers."})
    assert sync(context) == 300
    assert list_saved(context) == servers
  end
end
