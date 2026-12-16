defmodule Wardrik.Rates do
  @moduledoc false

  # Works out what a model is charged at from its price: the model's own rates, or another model's
  # catalog price, plus any markup.

  @rates [:input, :output, :cache_read, :cache_write]

  @doc """
  Returns the rates of the model `spec`, in dollars per million tokens, or a message that says
  what's wrong with its price.
  """
  @spec read(String.t(), keyword()) :: {:ok, WardrikCore.price()} | {:error, String.t()}
  def read(spec, price) do
    {markup, price} = Keyword.pop(price, :markup, 0)

    with {:ok, markup} <- check_markup(spec, markup),
         {:ok, rates} <- read_base(spec, price),
         do: {:ok, for({kind, rate} <- rates, do: {kind, rate * (1 + markup)})}
  end

  defp check_markup(_spec, markup) when is_number(markup), do: {:ok, markup}
  defp check_markup(spec, _markup), do: {:error, "#{spec}'s markup is a number."}

  defp read_base(spec, price) do
    case Keyword.split(price, [:priced_as]) do
      {[], rates} -> read_own(spec, rates)
      {[priced_as: model], []} -> read_catalog(spec, model)
      {_priced_as, _rates} -> {:error, "#{spec}'s price is another model's or its own."}
    end
  end

  defp read_catalog(spec, model) do
    case WardrikCore.price(model) do
      nil -> {:error, "#{model} has no price in dollars to price #{spec} as."}
      rates -> {:ok, rates}
    end
  end

  defp read_own(spec, rates) do
    case Keyword.split(rates, @rates) do
      {rates, []} -> check_complete(spec, rates)
      {_rates, [{key, _value} | _rest]} -> {:error, "#{spec}'s price has no #{key}."}
    end
  end

  defp check_complete(spec, rates) do
    if Keyword.has_key?(rates, :input) and Keyword.has_key?(rates, :output),
      do: {:ok, rates},
      else: {:error, "#{spec}'s price gives its input and output."}
  end
end
