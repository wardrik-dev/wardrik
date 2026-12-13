defmodule WardrikDaemon.Test.Proxy do
  @moduledoc false

  # A TCP proxy in front of a daemon. `cut/1` drops every connection open through it, as a
  # daemon's node does when it stops.

  def start(port) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, front} = :inet.port(listen)
    {:ok, open} = Agent.start_link(fn -> [] end)
    acceptor = spawn_link(fn -> accept(listen, port, open) end)
    :ok = :gen_tcp.controlling_process(listen, acceptor)
    %{port: front, open: open}
  end

  def cut(%{open: open}) do
    open
    |> Agent.get_and_update(&{&1, []})
    |> Enum.each(&Process.exit(&1, :kill))
  end

  defp accept(listen, port, open) do
    {:ok, client} = :gen_tcp.accept(listen)
    pid = spawn(fn -> pipe(client, port) end)
    :ok = :gen_tcp.controlling_process(client, pid)
    Agent.update(open, &[pid | &1])
    send(pid, :go)
    accept(listen, port, open)
  end

  defp pipe(client, port) do
    receive do
      :go -> :ok
    end

    {:ok, upstream} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: true])
    :ok = :inet.setopts(client, active: true)
    relay(client, upstream)
  end

  defp relay(client, upstream) do
    receive do
      {:tcp, ^client, data} ->
        :ok = :gen_tcp.send(upstream, data)
        relay(client, upstream)

      {:tcp, ^upstream, data} ->
        :ok = :gen_tcp.send(client, data)
        relay(client, upstream)

      {:tcp_closed, _socket} ->
        :ok
    end
  end
end
