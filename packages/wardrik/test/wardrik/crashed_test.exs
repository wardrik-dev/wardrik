defmodule Wardrik.CrashedTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.Test.Wardrik

  setup :start_wardrik

  setup %{wardrik: wardrik} do
    scope = owner(wardrik)
    definition = %{"agent" => "acme/triage", "model" => "anthropic:claude-haiku-4-5"}
    run!(scope, "agent.define", definition)
    run!(scope, "agent.stop", %{"agent" => "acme/triage"})
    %{scope: scope}
  end

  test "reading a sleeping agent that crashed for good says so", %{scope: scope} do
    at = ~U[2026-12-09 20:00:00.000Z]

    stub(WardrikCore, :fetch_crash, fn _agents, {"acme/triage", nil} ->
      {:ok, %{reason: "RuntimeError", at: at}}
    end)

    read = run!(scope, "agent.read", %{"agent" => "acme/triage"})

    assert read["status"] == "crashed"
    assert read["crashed_at"] == "2026-12-09T20:00:00.000Z"
    assert read["problem"] =~ "Its last crash: RuntimeError."
    assert read["problem"] =~ "Asking it something starts it again."
  end

  test "reading a sleeping agent that didn't crash says it's asleep", %{scope: scope} do
    stub(WardrikCore, :fetch_crash, fn _agents, _key -> :error end)

    read = run!(scope, "agent.read", %{"agent" => "acme/triage"})

    assert read["status"] == "asleep"
    refute Map.has_key?(read, "problem")
  end

  test "listing agents doesn't check for crashes", %{scope: scope} do
    reject(&WardrikCore.fetch_crash/2)

    assert %{"agents" => [%{"status" => "asleep"}]} = run!(scope, "agents.list", %{})
  end
end
