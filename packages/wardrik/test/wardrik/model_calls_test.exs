defmodule Wardrik.ModelCallsTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Wardrik.Context

  defp context do
    span = WardrikCore.Span.root()

    Context.new(
      agent_id: "acme/research",
      model: "anthropic:claude-haiku-4-5",
      step: :turn,
      span: span
    )
  end

  test "subagent/3 runs WardrikCore's subagent with the same arguments" do
    context = context()
    measurements = %{input_tokens: 10}

    expect(WardrikCore, :subagent, fn ^context, "Find releases.", [name: "researcher"] ->
      {:ok, %{text: "Two.", labels: []}, measurements}
    end)

    assert {:ok, %{text: "Two.", labels: []}, ^measurements} =
             Wardrik.subagent(context, "Find releases.", name: "researcher")
  end

  test "subagent/3 passes no options when none are given" do
    context = context()
    expect(WardrikCore, :subagent, fn ^context, "Go.", [] -> {:error, :timeout, %{}} end)

    assert {:error, :timeout, %{}} = Wardrik.subagent(context, "Go.")
  end

  test "generate/1 and evaluate/2 run WardrikCore's with the same arguments" do
    context = context()
    generated = %{context | response: {:ok, :done}}
    args = [model: "typesafe:jev-latest", state: "Down.", questions: %{}]

    expect(WardrikCore, :generate, fn ^context -> {:ok, generated} end)
    expect(WardrikCore, :evaluate, fn ^context, ^args -> {:ok, %{}, %{}} end)

    assert {:ok, ^generated} = Wardrik.generate(context)
    assert {:ok, %{}, %{}} = Wardrik.evaluate(context, args)
  end

  test "price/1 and context_window/1 return the model catalog's values" do
    model = "anthropic:claude-haiku-4-5"
    catalog_price = WardrikCore.price(model)
    catalog_window = WardrikCore.context_window(model)

    assert Wardrik.price(model) == catalog_price
    assert Wardrik.context_window(model) == catalog_window
    assert Wardrik.price("nobody:nothing") == nil
  end
end
