defmodule Wardrik.HTTP.OfferAdapterTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Wardrik.HTTP.OfferAdapter
  alias Wardrik.HTTP.Test.Worker

  @lookup %{"name" => "lookup", "inputSchema" => %{"type" => "object"}}

  @wait 5_000

  defmodule OldServer do
    @moduledoc "A server that defines only the deprecated `offer/2`."

    def offer(%Wardrik.Scope{wardrik: name}, tools),
      do: Wardrik.Testing.Server.tell(name, {:offered_old, self(), tools})

    defdelegate answer(call, message), to: Wardrik.Testing.Server
  end

  test "calls a server's offer/1 directly" do
    assert OfferAdapter.wrap(Wardrik.Testing.Server) == {Wardrik.Testing.Server, :offer, []}
  end

  test "offers to a server that defines only offer/2, and warns once when the endpoint starts",
       context do
    name = :"server #{context.test}"
    :ok = Wardrik.HTTP.Test.start(name, ["wrk_shop"])

    {http, log} =
      with_log(fn ->
        start_supervised!(
          {Wardrik.HTTP.Endpoint,
           server: {OldServer, name},
           authenticator: {Wardrik.HTTP.Test.Authenticator, []},
           port: 0}
        )
      end)

    warnings =
      log
      |> String.split(inspect(OldServer) <> " defines offer/2")
      |> length()

    assert warnings == 2
    assert log =~ "%Wardrik.Server.Offer{}"

    {:ok, {_ip, port}} = ThousandIsland.listener_info(http)
    url = "ws://localhost:#{port}/v1/workers"

    {_worker, log} = with_log(fn -> list_tools(url) end)

    refute log =~ "defines offer/2"
  end

  defp list_tools(url) do
    {:ok, worker} = Worker.start(url, "wrk_shop", self())

    assert_receive {:worker, %{"method" => "initialize", "id" => id}}, @wait
    Worker.send_message(worker, %{"jsonrpc" => "2.0", "id" => id, "result" => %{}})

    assert_receive {:worker, %{"method" => "tools/list", "id" => list}}, @wait

    Worker.send_message(worker, %{
      "jsonrpc" => "2.0",
      "id" => list,
      "result" => %{"tools" => [@lookup]}
    })

    assert_receive {:offered_old, _pid, [@lookup]}, @wait
    worker
  end
end
