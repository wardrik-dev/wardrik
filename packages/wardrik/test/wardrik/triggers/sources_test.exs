defmodule Wardrik.Triggers.SourcesTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  defmodule Gauge do
    @moduledoc "A source that reads a gauge's name under `gauge`, and never finds anything new."
    @behaviour Wardrik.Triggers.Source

    @impl true
    def key(_opts), do: "gauge"

    @impl true
    def decode(name, _opts) when is_binary(name), do: {:ok, name}
    def decode(_name, _opts), do: {:error, "gauge is a gauge's name"}

    @impl true
    def encode(name, _opts), do: name

    @impl true
    def poll(%Wardrik.Triggers.Source.Poll{kept: kept}, _opts), do: {:nothing_new, kept}
  end

  @trigger %{"name" => "tank", "every" => "1h", "gauge" => "tank", "prompt" => "Refill?"}

  defp start(context, triggers) do
    {_fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    name = :"wardrik #{context.test}"

    wardrik =
      Wardrik.new(
        endpoints: endpoints,
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, name},
        name: name,
        store: store,
        triggers: triggers
      )

    start_supervised!({Wardrik.Store, store}, id: {:store, name})
    start_supervised!({Wardrik, wardrik}, id: {:wardrik, name})
    owner(wardrik)
  end

  test "an agent's trigger polls a source the host gives Wardrik, by the source's key", context do
    scope = start(context, sources: [{Gauge, []}])

    run!(scope, "agent.define", %{
      "agent" => "acme/tank",
      "model" => "anthropic:claude-haiku-4-5",
      "triggers" => [@trigger]
    })

    assert %{
             "definition" => %{"triggers" => [%{"gauge" => "tank"}]},
             "next_runs" => %{"tank" => _}
           } =
             run!(scope, "agent.definition", %{"agent" => "acme/tank"})

    assert {:error, %Wardrik.Error{message: message}} =
             Wardrik.run(scope, "agent.trigger_set", %{
               "agent" => "acme/tank",
               "trigger" => "tank",
               "every" => "1h",
               "gauge" => 1,
               "prompt" => "Refill?"
             })

    assert message =~ "gauge is a gauge's name"
  end

  test "an agent's trigger can't name a source the host didn't give", context do
    scope = start(context, [])

    assert {:error, %Wardrik.Error{message: message}} =
             Wardrik.run(scope, "agent.define", %{
               "agent" => "acme/tank",
               "model" => "anthropic:claude-haiku-4-5",
               "triggers" => [@trigger]
             })

    assert message =~ "gauge is not a setting of a trigger"
  end
end
