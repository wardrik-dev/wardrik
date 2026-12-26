defmodule WardrikDaemon.Test.Link do
  @moduledoc """
  Serves a broker's link URL. Each request takes the next answer from the answers that
  `start/1` was given, and tells the test of the request's body.
  """
  @behaviour Plug

  @doc "Serves `answers`, each a `{status, body}`, on a free port. Returns the link URL."
  @spec start([{pos_integer(), map()}]) :: String.t()
  def start(answers) do
    port = WardrikDaemon.Test.free_port()
    {:ok, script} = Agent.start_link(fn -> answers end)

    ExUnit.Callbacks.start_supervised!(
      {Bandit, plug: {__MODULE__, {self(), script}}, port: port, ip: {127, 0, 0, 1}}
    )

    "http://127.0.0.1:#{port}/link"
  end

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, {test, script}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    send(test, {:link, JSON.decode!(body)})
    {status, answer} = Agent.get_and_update(script, fn [next | rest] -> {next, rest} end)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, JSON.encode!(answer))
  end
end
