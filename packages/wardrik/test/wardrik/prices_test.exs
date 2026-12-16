defmodule Wardrik.PricesTest do
  use ExUnit.Case, async: false
  use Mimic

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  @model "zai_coding_plan:glm-5.1"

  setup :set_mimic_global

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        prices: %{@model => [priced_as: "zai:glm-5.1", markup: 0.5]}
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{wardrik: wardrik, scope: owner(wardrik)}
  end

  test "counts a model call at the price it's given", %{wardrik: wardrik, scope: scope} do
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
      {:ok, %{answer("Done.") | usage: %{input_tokens: 1_000_000, output_tokens: 0}}}
    end)

    run!(scope, "agent.define", %{"agent" => "acme/scout", "model" => @model})
    run!(scope, "agent.ask", %{"agent" => "acme/scout", "content" => "Look"})

    assert %{"data" => %{"cost" => %{"micro_usd" => 2_100_000}}} =
             until("wardrik.message.completed")

    assert %{"usd" => usd} = Wardrik.Spending.today(wardrik, "acme/scout")
    assert_in_delta usd, 2.1, 1.0e-9
  end

  @saved "zai_coding_plan:glm-4.7"

  test "a running agent uses a price from its next turn", %{scope: scope} do
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
      {:ok, %{answer("Done.") | usage: %{input_tokens: 1_000_000, output_tokens: 0}}}
    end)

    run!(scope, "agent.define", %{"agent" => "acme/scout", "model" => @saved})

    assert ask_cost(scope) == nil

    assert {:ok, %Wardrik.Price{model: @saved, source: :runtime, rates: %{"input" => 3.0}}} =
             Wardrik.Prices.put(scope, @saved, input: 2, output: 4, markup: 0.5)

    assert ask_cost(scope) == %{"micro_usd" => 3_000_000, "source" => "catalog"}

    assert {:ok, %Wardrik.Price{price: %{"input" => 2, "output" => 4, "markup" => 0.5}}} =
             Wardrik.Prices.remove(scope, @saved)

    assert ask_cost(scope) == nil
  end

  defp ask_cost(scope) do
    run!(scope, "agent.ask", %{"agent" => "acme/scout", "content" => "Look"})
    %{"data" => data} = until("wardrik.message.completed")
    data["cost"]
  end

  test "an agent started from code uses a saved price", %{wardrik: wardrik, scope: scope} do
    stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
      {:ok, %{answer("Done.") | usage: %{input_tokens: 1_000_000, output_tokens: 0}}}
    end)

    {:ok, _price} = Wardrik.Prices.put(scope, @saved, input: 2, output: 4)
    {:ok, _pid} = Wardrik.start_agent(wardrik, agent_id: "acme/scout", model: @saved)
    assert %{"micro_usd" => 2_000_000} = ask_cost(scope)
  end

  test "lists, replaces and removes prices, and keeps those it starts with", %{scope: scope} do
    assert {:ok, _price} = Wardrik.Prices.put(scope, @saved, priced_as: "zai:glm-5.1")
    assert {:ok, _price} = Wardrik.Prices.put(scope, @saved, input: 1, output: 2)

    assert {:ok,
            [
              %Wardrik.Price{model: @saved, source: :runtime, price: %{"input" => 1}},
              %Wardrik.Price{model: @model, source: :config, rates: %{"input" => 2.1}}
            ]} = Wardrik.Prices.list(scope)

    assert {:error, %Wardrik.Error{type: :conflict}} =
             Wardrik.Prices.put(scope, @model, input: 1, output: 2)

    assert {:error, %Wardrik.Error{type: :invalid_request}} =
             Wardrik.Prices.remove(scope, @model)

    assert {:ok, _price} = Wardrik.Prices.remove(scope, @saved)
    assert {:error, %Wardrik.Error{type: :not_found}} = Wardrik.Prices.remove(scope, @saved)
  end

  test "refuses a price it can't use", %{scope: scope} do
    for {model, price, message} <- [
          {"nope", [input: 1, output: 1], "nope isn't a model"},
          {@saved, [input: 1], "gives its input and output"},
          {@saved, [priced_as: "nope:nope"], "nope:nope has no price"},
          {@saved, [priced_as: "zai:glm-5.1", input: 1], "another model's or its own"}
        ] do
      assert {:error, %Wardrik.Error{type: :invalid_request, message: refused}} =
               Wardrik.Prices.put(scope, model, price)

      assert refused =~ message
    end
  end

  test "an agent starts without a saved price whose model the catalog stopped pricing", %{
    wardrik: wardrik,
    scope: scope
  } do
    price = %{owner: "deployment", name: @saved, price: %{"priced_as" => "nope:nope"}}
    :ok = Wardrik.Owned.put(wardrik, Wardrik.Operations.Prices, price)

    run!(scope, "agent.define", %{"agent" => "acme/scout", "model" => @saved})
    prices = Wardrik.Operations.Prices.all(wardrik)
    refute Map.has_key?(prices, @saved)

    assert {:ok, [%Wardrik.Price{model: @saved, rates: nil}, _declared]} =
             Wardrik.Prices.list(scope)
  end

  test "reads a price from its rates, or another model's" do
    assert Wardrik.Setup.price("x:y", input: 1.0, output: 2.0, markup: 1.0) == [
             input: 2.0,
             output: 4.0
           ]

    assert_raise ArgumentError, "x:y's price gives its input and output.", fn ->
      Wardrik.Setup.price("x:y", input: 1.0)
    end

    assert_raise ArgumentError, "x:y's price has no per.", fn ->
      Wardrik.Setup.price("x:y", input: 1.0, output: 1.0, per: :day)
    end

    assert_raise ArgumentError, "x:y's markup is a number.", fn ->
      Wardrik.Setup.price("x:y", input: 1.0, output: 1.0, markup: "lots")
    end

    assert_raise ArgumentError, "x:y's price is another model's or its own.", fn ->
      Wardrik.Setup.price("x:y", priced_as: "zai:glm-5.1", input: 1.0)
    end

    assert_raise ArgumentError, "nope:nope has no price in dollars to price x:y as.", fn ->
      Wardrik.Setup.price("x:y", priced_as: "nope:nope")
    end
  end
end
