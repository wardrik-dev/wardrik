defmodule WardrikDaemon.ListenerTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog, only: [with_log: 1]
  import WardrikDaemon.Test, only: [free_port: 0]

  defmodule Hello do
    @moduledoc false
    def init(opts), do: opts
    def call(conn, _opts), do: Plug.Conn.send_resp(conn, 200, "hello")
  end

  test "takes the port over once the node holding it lets it go" do
    port = free_port()
    {:ok, held} = :gen_tcp.listen(port, ip: {127, 0, 0, 1}, reuseaddr: true)
    # The Req connection stays open, and Bandit would wait 15 seconds for it as the test ends.
    bandit = [
      plug: Hello,
      port: port,
      ip: {127, 0, 0, 1},
      thousand_island_options: [shutdown_timeout: 100]
    ]

    # It tries once as it starts, then once a minute; the test asks for the next try itself.
    {listener, log} =
      with_log(fn ->
        start_supervised!({WardrikDaemon.Listener, bandit: bandit, retry: 60_000})
      end)

    assert log =~ "Another node holds port #{port}"
    # The held socket takes connections and never answers, so a short wait stands for refused.
    assert {:error, _refused} = get(port, receive_timeout: 200)

    :ok = :gen_tcp.close(held)
    send(listener, :listen)
    _state = :sys.get_state(listener)

    assert {:ok, %{status: 200, body: "hello"}} = get(port)
  end

  test "stops Bandit before it stops" do
    port = free_port()
    # The Req connection stays open, and Bandit would wait 15 seconds for it as the test ends.
    bandit = [
      plug: Hello,
      port: port,
      ip: {127, 0, 0, 1},
      thousand_island_options: [shutdown_timeout: 100]
    ]

    listener = start_supervised!({WardrikDaemon.Listener, bandit: bandit, retry: 60_000})
    assert {:ok, %{status: 200}} = get(port)

    %{server: server} = :sys.get_state(listener)

    ref = Process.monitor(server)
    :ok = stop_supervised(WardrikDaemon.Listener)

    # Bandit was down before the listener returned, not after.
    assert_received {:DOWN, ^ref, :process, ^server, _reason}
    assert {:error, _refused} = get(port)
  end

  test "queues 4096 connections that aren't accepted yet, unless the host sets its own backlog" do
    for {island, backlog} <- [
          {[shutdown_timeout: 100], 4_096},
          {[shutdown_timeout: 100, transport_options: [backlog: 64]], 64}
        ] do
      bandit = [
        plug: Hello,
        port: free_port(),
        ip: {127, 0, 0, 1},
        thousand_island_options: island
      ]

      listener = start_supervised!({WardrikDaemon.Listener, bandit: bandit, retry: 60_000})
      %{server: server} = :sys.get_state(listener)

      %{listener_span: %{start_metadata: %{transport_options: transport}}} =
        server
        |> ThousandIsland.Server.listener_pid()
        |> :sys.get_state()

      assert transport[:backlog] == backlog
      :ok = stop_supervised(WardrikDaemon.Listener)
    end
  end

  defp get(port, opts \\ []), do: Req.get("http://127.0.0.1:#{port}/", [retry: false] ++ opts)
end
