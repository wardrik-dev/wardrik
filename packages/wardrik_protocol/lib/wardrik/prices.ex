defmodule Wardrik.Prices do
  @moduledoc """
  Operations on what models cost, for models that the model catalog has no price for or prices
  differently.

  Budgets count what a run costs, so a model without a price can't run under one: see
  [Policies](https://hexdocs.pm/wardrik/policies.html).

      Wardrik.Prices.put(scope, "zai_coding_plan:glm-5.3-flash", priced_as: "zai:glm-5.3-flash")
      #=> {:ok, %Wardrik.Price{model: "zai_coding_plan:glm-5.3-flash", source: :runtime, ...}}

  Prices apply to every agent, and spending limits in dollars depend on them. Your authorizer
  decides `price.read`, `price.put` and `price.delete` on the deployment. You can't change the
  price of a model that Wardrik's `:prices` option names.
  """

  use Wardrik.Operations.Functions, prefix: "prices"
end
