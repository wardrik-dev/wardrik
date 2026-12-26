defmodule Wardrik.ConfigureTest do
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog
  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  @endpoint [model: "openai:gpt-4o-mini", base_url: "http://localhost:9931/v1"]

  setup :set_mimic_global

  setup context do
    name = :"wardrik #{context.test}"
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, name},
        name: name,
        store: store,
        endpoints: %{"local" => @endpoint}
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    test = self()
    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)

    stub(ReqLLM, :stream_text, fn _model, _messages, opts ->
      send(test, {:called, opts[:base_url], opts[:temperature]})
      {:ok, answer("Done.")}
    end)

    %{name: name, wardrik: wardrik, scope: owner(wardrik)}
  end

  defp ask(scope), do: run!(scope, "agent.ask", %{"agent" => "acme/scout", "content" => "Look"})

  test "a running agent uses new model settings from its next turn", context do
    %{name: name, scope: scope} = context
    run!(scope, "agent.define", %{"agent" => "acme/scout", "model" => "local"})
    ask(scope)
    assert_receive {:called, "http://localhost:9931/v1", nil}

    moved = Keyword.put(@endpoint, :base_url, "http://localhost:9932/v1")

    :ok =
      Wardrik.configure(name, endpoints: %{"local" => moved}, model_options: [temperature: 0.5])

    ask(scope)
    assert_receive {:called, "http://localhost:9932/v1", 0.5}
  end

  test "a process that kept the struct wakes agents with the new settings", context do
    %{name: name, wardrik: kept, scope: scope} = context
    :ok = Wardrik.configure(name, endpoints: %{"local" => @endpoint, "spare" => @endpoint})
    run!(scope, "agent.define", %{"agent" => "acme/scout", "model" => "spare"})

    assert {:ok, definition} = Wardrik.Operations.Running.definition(kept, "acme/scout")

    assert {:ok, opts} = Wardrik.Resolution.resolve(kept, "acme/scout", definition)
    assert opts[:model] == "spare"
  end

  test "an agent whose endpoint is gone keeps its settings, and the log says why", context do
    %{name: name, scope: scope} = context
    run!(scope, "agent.define", %{"agent" => "acme/scout", "model" => "local"})

    log = capture_log(fn -> assert :ok = Wardrik.configure(name, endpoints: %{}) end)
    assert log =~ "keeps its old model settings"
    assert log =~ "acme/scout"

    ask(scope)
    assert_receive {:called, "http://localhost:9931/v1", nil}
  end

  test "keeps what it isn't given, and refuses other options", %{name: name} do
    :ok = Wardrik.configure(name, model_options: [temperature: 0.5])

    assert %{endpoints: %{"local" => @endpoint}, model_options: [temperature: 0.5]} =
             Wardrik.Instance.fetch!(name)

    assert_raise NimbleOptions.ValidationError, fn -> Wardrik.configure(name, store: nil) end
  end
end
