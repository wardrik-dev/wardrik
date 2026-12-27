defmodule Wardrik.Operations.RunningTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.Test.Wardrik

  alias Wardrik.Operations.Running
  setup :start_wardrik

  test "takes an agent another node started first as started", %{wardrik: wardrik} do
    elsewhere = start_agent(wardrik, "acme/elsewhere")

    stub(WardrikCore, :start_agent, fn _agents, _opts ->
      {:error, {:already_started, elsewhere}}
    end)

    assert {:ok, ^elsewhere} =
             Running.bring(wardrik,
               agent_id: "acme/raced",
               model: "anthropic:claude-haiku-4-5",
               capabilities: [Wardrik.Test.Tools]
             )
  end

  test "starts an agent again when a lookup still finds it after it stopped", %{wardrik: wardrik} do
    stopped = start_agent(wardrik, "acme/stopped")

    :ok =
      wardrik
      |> Wardrik.agents()
      |> WardrikCore.delete("acme/stopped")

    stub(WardrikCore, :whereis, fn _agents, _agent -> stopped end)

    assert {:ok, pid} =
             Running.bring(wardrik,
               agent_id: "acme/stopped",
               model: "anthropic:claude-haiku-4-5",
               capabilities: [Wardrik.Test.Tools]
             )

    assert pid != stopped
    assert Process.alive?(pid)
  end

  test "says the store is busy, in plain words, when the store drops the agent's load",
       %{wardrik: wardrik} do
    dropped = %DBConnection.ConnectionError{
      message:
        "[Elixir.Wardrik.Store.Ecto.Repo] connection not available and request was dropped",
      reason: :queue_timeout
    }

    stacktrace = [{Ecto.Adapters.SQL, :raise_sql_call_error, 1, []}]

    stub(WardrikCore, :start_agent, fn _agents, _opts -> {:error, {dropped, stacktrace}} end)

    assert {:error, %Wardrik.Error{type: :unavailable, message: message}} =
             Running.bring(wardrik,
               agent_id: "acme/dropped",
               model: "anthropic:claude-haiku-4-5",
               capabilities: [Wardrik.Test.Tools]
             )

    assert message ==
             "acme/dropped didn't start because the store is busy. Try again in a moment."
  end
end
