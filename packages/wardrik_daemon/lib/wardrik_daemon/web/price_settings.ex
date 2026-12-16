defmodule WardrikDaemon.Web.PriceSettings do
  @moduledoc false

  # Gives the dashboard's Model prices page the deployment's prices. No owner has prices of their
  # own, so the page has no owner to choose.

  @behaviour WardrikWeb.Settings

  @input WardrikProtocol.schema("price_input")
  @rates %{"input" => "input_rate", "output" => "output_rate"}

  @impl true
  def owners(_scope, _opts), do: []

  @impl true
  def list(scope, _owner, _opts) do
    with {:ok, %{"prices" => prices}} <- Wardrik.run(scope, "prices.list", %{}),
         do: {:ok, Enum.map(prices, &show/1)}
  end

  @impl true
  def columns(_opts),
    do: [
      {"Input, per million tokens", "input_rate"},
      {"Output, per million tokens", "output_rate"},
      {"Priced as", "priced_as"}
    ]

  @impl true
  def schema(_opts) do
    properties = Map.put(@input["properties"], "name", %{"type" => "string"})

    @input
    |> Map.put("properties", properties)
    |> Map.put("required", ["name"])
  end

  @impl true
  def common(_opts), do: ~w(name priced_as input output)

  @impl true
  def put(scope, _owner, input, _opts) do
    {model, price} = Map.pop!(input, "name")
    Wardrik.run(scope, "prices.put", Map.put(price, "model", model))
  end

  @impl true
  def remove(scope, _owner, model, _opts) do
    with {:ok, _removed} <- Wardrik.run(scope, "prices.remove", %{"model" => model}), do: :ok
  end

  defp show(%{"model" => model, "source" => source, "price" => price} = item) do
    rates = Map.get(item, "rates", %{})

    shown =
      for {kind, key} <- @rates, rate = rates[kind], into: %{}, do: {key, format_dollars(rate)}

    Map.merge(shown, %{
      "name" => model,
      "source" => source,
      "priced_as" => price["priced_as"],
      "input" => price
    })
  end

  # Two decimals, or up to four for a rate that needs them: $1.40, $0.165.
  defp format_dollars(rate) do
    dollars = :erlang.float_to_binary(rate / 1, decimals: 4)
    "$" <> String.replace(dollars, ~r/0{1,2}$/, "")
  end
end
