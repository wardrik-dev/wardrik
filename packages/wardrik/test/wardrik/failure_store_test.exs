defmodule Wardrik.FailureStoreTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Wardrik.Test.Wardrik

  alias Wardrik.FailureStore

  setup context do
    started = start_wardrik(context)
    scope = Wardrik.as(started.wardrik.name, maria())
    Map.put(started, :scope, scope)
  end

  defp fail(reason) do
    capture_log(fn -> send(self(), {:message, Wardrik.Reason.message(reason)}) end)
    assert_received {:message, message}
    [key] = Regex.run(~r/fail_[a-z2-7]{15}/, message)
    key
  end

  test "reads a failure by the key its message gave, with secrets removed", %{scope: scope} do
    reason = %{
      error: {:closed, "https://ana:hunter2@x.test/mcp?token=abc123&page=2"},
      headers: %{"authorization" => "Bearer xyz789", "x-api-key" => "k-555"},
      password: "swordfish",
      sent: "xoxb-1234567890-abcdef"
    }

    key = fail(reason)

    assert %{"key" => ^key, "at" => at, "reason" => text} =
             run!(scope, "failures.get", %{"key" => key})

    assert {:ok, _at, 0} = DateTime.from_iso8601(at)
    assert text =~ ":closed"
    assert text =~ "page=2"

    for secret <- ~w(hunter2 abc123 xyz789 k-555 swordfish xoxb-1234567890) do
      refute text =~ secret
    end
  end

  test "says there's no failure for a key it doesn't keep", %{scope: scope} do
    assert {:error, %Wardrik.Error{type: :not_found, message: message}} =
             Wardrik.run(scope, "failures.get", %{"key" => "fail_aaaaaaaaaaaaaaa"})

    assert message =~ "kept for an hour"
  end

  test "restarts with no failures after a crash, and the agents keep running", context do
    %{wardrik: wardrik, scope: scope} = context
    agent = start_agent(wardrik, "acme/keeper")

    key = fail({:gone, 1})
    assert {:ok, _failure} = FailureStore.fetch(wardrik.name, key)

    kill_store(wardrik)

    assert {:error, %Wardrik.Error{type: :not_found}} =
             Wardrik.run(scope, "failures.get", %{"key" => key})

    again = fail({:gone, 2})
    assert {:ok, _failure} = FailureStore.fetch(wardrik.name, again)

    services =
      wardrik.name
      |> Module.concat(Services)
      |> Process.whereis()

    ref = Process.monitor(services)
    for _crash <- 1..2, do: kill_store(wardrik)
    store = find_store(wardrik)
    Process.exit(store, :kill)
    assert_receive {:DOWN, ^ref, :process, ^services, _reason}

    assert is_pid(find_store(wardrik))
    last = fail({:gone, 3})
    assert {:ok, _failure} = FailureStore.fetch(wardrik.name, last)
    assert Process.alive?(agent)
  end

  defp kill_store(wardrik) do
    store = find_store(wardrik)
    ref = Process.monitor(store)
    Process.exit(store, :kill)
    assert_receive {:DOWN, ^ref, :process, ^store, :killed}
    find_store(wardrik)
  end

  defp find_store(wardrik) do
    for part <- [Parts, Services] do
      wardrik.name
      |> Module.concat(part)
      |> Supervisor.which_children()
    end

    wardrik.name
    |> FailureStore.name()
    |> Process.whereis()
  end
end
