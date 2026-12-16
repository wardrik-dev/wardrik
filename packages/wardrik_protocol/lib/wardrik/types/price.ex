defmodule Wardrik.Price do
  @moduledoc """
  What a model costs, instead of the model catalog's price.

    * `:model` - the model, as agents' definitions name it.
    * `:source` - `:config` for a price in Wardrik's `:prices` option, `:runtime` for one saved since.
    * `:price` - the price as it was saved: its rates, or `"priced_as"`, with any `"markup"`.
    * `:rates` - what model calls are charged, in dollars per million tokens, after `"priced_as"`
      and `"markup"` are applied. `nil` when the catalog no longer has a price for the
      `"priced_as"` model.
  """

  use Wardrik.Type,
    schema: ["price"],
    fields: [
      model: "model",
      source: {"source", [:config, :runtime]},
      price: "price",
      rates: "rates"
    ]
end
