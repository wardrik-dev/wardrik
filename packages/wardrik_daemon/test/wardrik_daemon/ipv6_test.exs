defmodule WardrikDaemon.IPv6Test do
  use ExUnit.Case, async: true

  defmodule Hello do
    @moduledoc false
    @behaviour Plug

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, _opts), do: Plug.Conn.send_resp(conn, 200, "hello")
  end

  # localhost names both 127.0.0.1 and ::1. The server listens on ::1 alone, so a connection
  # that tries only IPv4 is refused.
  setup do
    server =
      start_supervised!(
        {Bandit, plug: Hello, ip: {0, 0, 0, 0, 0, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{url: "http://localhost:#{port}/"}
  end

  test "requests reach a host that has only an IPv6 address", %{url: url} do
    assert %{status: 200, body: "hello"} = Req.get!(url, retry: false)
  end

  test "model calls reach a host that has only an IPv6 address", %{url: url} do
    request = Finch.build(:get, url)
    assert {:ok, %{status: 200}} = Finch.request(request, ReqLLM.Finch)
  end
end
