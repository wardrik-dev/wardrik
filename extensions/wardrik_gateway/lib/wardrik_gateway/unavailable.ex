defmodule WardrikGateway.Unavailable do
  @moduledoc """
  Returned when no model could take a call within the gateway's `:wait`: each model's breaker was
  open, its provider was at its limit, or it was full. `WardrikCore.Retry` then applies.
  """

  defexception [:models]

  @type t() :: %__MODULE__{models: [String.t()]}

  @impl Exception
  def message(%__MODULE__{models: models}),
    do: "No model could take the call in time: #{Enum.join(models, ", ")}."
end
