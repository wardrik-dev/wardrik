defmodule WardrikDaemon.AgentNamesTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.AgentNames
  alias WardrikDaemon.AgentRecords

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})
    store = Wardrik.Store.scope(store, "wardrik_daemon")
    {:ok, acme} = AgentRecords.create(store, owner: "acme", name: "triage", source: :api)
    {:ok, home} = AgentRecords.create(store, owner: "default", name: "triage", source: :api)
    %{config: %{store: store, org: "default"}, acme: acme.id, home: home.id}
  end

  defp find(context, owner, name),
    do: AgentNames.find(%Wardrik.AgentDirectory.Request{owner: owner, name: name}, context.config)

  test "finds a name or an ID in the org of the run's owner", context do
    assert find(context, "acme", "triage") == {:ok, context.acme}
    assert find(context, "acme/@jon", "triage") == {:ok, context.acme}
    assert find(context, "deployment", "triage") == {:ok, context.home}
    assert find(context, "acme", context.acme) == {:ok, context.acme}
    assert find(context, "acme", context.home) == :error
    assert find(context, "acme", "writer") == :error
  end
end
