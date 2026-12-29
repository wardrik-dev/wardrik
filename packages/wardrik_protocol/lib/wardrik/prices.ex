defmodule Wardrik.Prices do
  @moduledoc """
  Sets what a model costs, for a model that Wardrik has no price for or that you pay a different
  price for.

  Wardrik knows the prices of common models from a catalog, and uses them to count what each run
  costs. If a policy has a budget in dollars, a model without a price can't run. Set its price
  here, or give it the price of another model with `:priced_as`.
  [Policies](https://hexdocs.pm/wardrik/policies.html) introduces budgets.

      Wardrik.Prices.put(scope, "zai_coding_plan:glm-5.3-flash", priced_as: "zai:glm-5.3-flash")
      #=> {:ok, %Wardrik.Price{model: "zai_coding_plan:glm-5.3-flash", source: :runtime, ...}}

  Prices apply to every agent, and budgets in dollars depend on them, so let only administrators
  change them. Your authorizer decides `price.read`, `price.put` and `price.delete` on the
  deployment. You can't change the price of a model that Wardrik's `:prices` option names.
  """

  use Wardrik.Operations.Functions, prefix: "prices"
end
