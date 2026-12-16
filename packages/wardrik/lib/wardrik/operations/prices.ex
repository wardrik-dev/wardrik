defmodule Wardrik.Operations.Prices do
  @moduledoc false

  # What models cost, over the model catalog's prices. The deployment holds every price, because
  # spending limits in dollars depend on them. A model that Wardrik's `:prices` option names keeps
  # that price. Models are kept by their catalog name, so two names for one model share a price.

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Owned
  alias Wardrik.Rates
  alias Wardrik.Resolution
  alias Wardrik.Scope

  @fields %{
    "priced_as" => :priced_as,
    "input" => :input,
    "output" => :output,
    "cache_read" => :cache_read,
    "cache_write" => :cache_write,
    "markup" => :markup
  }

  @impl Wardrik.Owned
  def kind, do: "prices"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%{owner: owner, name: model, price: price}),
    do: %{"owner" => owner, "model" => model, "price" => price}

  @impl Wardrik.Format
  def load(1, %{"owner" => owner, "model" => model, "price" => price}),
    do: {:ok, %{owner: owner, name: model, price: price}}

  @doc "Lists the saved prices, and those Wardrik's `:prices` option names."
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, _input) do
    declared = for {model, rates} <- list_declared(wardrik), do: show_declared(model, rates)
    saved = for price <- list_saved(wardrik), do: show_saved(price)
    {:ok, %{"prices" => Enum.sort_by(declared ++ saved, & &1["model"])}}
  end

  @doc "Saves a model's price, or replaces it. Running agents use it from their next turn."
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{wardrik: wardrik} = scope, %{"model" => model} = input) do
    fields = Map.delete(input, "model")

    with {:ok, name} <- name_model(model),
         :ok <- check_undeclared(wardrik, name, :conflict),
         {:ok, _rates} <- check_rates(name, fields),
         price = %{owner: Owned.deployment(), name: name, price: fields},
         :ok <- Owned.put(wardrik, __MODULE__, price) do
      apply_change(scope, "price.saved", name)
      {:ok, show_saved(price)}
    end
  end

  @doc "Removes a model's saved price. Returns it as it was."
  @spec remove(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Scope{wardrik: wardrik} = scope, %{"model" => model}) do
    name = find_name(model)

    with :ok <- check_undeclared(wardrik, name, :invalid_request),
         {:ok, price} <- fetch(wardrik, name) do
      :ok = Owned.delete(wardrik, __MODULE__, price.owner, name)
      apply_change(scope, "price.removed", name)
      {:ok, show_saved(price)}
    end
  end

  @doc """
  Returns every model's rates, for an agent's `:prices`. A saved price whose `priced_as` model has
  no catalog price any more is left out, so the model has no price and its agents still start.
  """
  @spec all(Wardrik.t()) :: %{String.t() => WardrikCore.price()}
  def all(wardrik) do
    saved =
      for %{name: name, price: fields} <- list_saved(wardrik),
          {:ok, rates} <- [read_rates(name, fields)],
          into: %{},
          do: {name, rates}

    Map.merge(saved, list_declared(wardrik))
  end

  defp list_saved(wardrik), do: Owned.own(wardrik, __MODULE__, Owned.deployment())

  defp list_declared(wardrik),
    do: Map.new(wardrik.prices, fn {model, rates} -> {find_name(model), rates} end)

  defp fetch(wardrik, name) do
    reference = Owned.reference(Owned.deployment(), name)

    case Owned.get(wardrik, __MODULE__, reference) do
      nil -> {:error, Error.new(:not_found, "#{name} has no saved price.")}
      price -> {:ok, price}
    end
  end

  defp name_model(model) do
    case ReqLLM.model(model) do
      {:ok, found} ->
        {:ok, LLMDB.Model.spec(found)}

      {:error, _reason} ->
        {:error,
         Error.new(
           :invalid_request,
           "#{model} isn't a model. Models are named as provider:model, such as " <>
             "anthropic:claude-haiku-4-5."
         )}
    end
  end

  # A model the catalog no longer knows keeps the name it was saved with, so it can be removed.
  defp find_name(model) do
    case name_model(model) do
      {:ok, name} -> name
      {:error, _unknown} -> model
    end
  end

  defp check_undeclared(wardrik, name, type) do
    declared = list_declared(wardrik)

    if Map.has_key?(declared, name),
      do:
        {:error,
         Error.new(
           type,
           "The price of #{name} comes from the deployment's configuration, and can be changed " <>
             "only there."
         )},
      else: :ok
  end

  defp check_rates(name, fields) do
    with {:error, message} <- read_rates(name, fields),
         do: {:error, Error.new(:invalid_request, message)}
  end

  defp read_rates(name, fields) do
    price = for {key, value} <- fields, do: {Map.fetch!(@fields, key), value}
    Rates.read(name, price)
  end

  defp show_declared(model, rates) do
    rates = show_rates(rates)
    %{"model" => model, "source" => "config", "price" => rates, "rates" => rates}
  end

  defp show_saved(%{name: name, price: fields}) do
    price = %{"model" => name, "source" => "runtime", "price" => fields}

    case read_rates(name, fields) do
      {:ok, rates} -> Map.put(price, "rates", show_rates(rates))
      {:error, _unpriced} -> price
    end
  end

  # Rounded, so a markup doesn't show 4.84 as 4.840000000000001.
  defp show_rates(rates),
    do: Map.new(rates, fn {kind, rate} -> {Atom.to_string(kind), Float.round(rate / 1, 6)} end)

  defp apply_change(%Scope{wardrik: wardrik} = scope, type, name) do
    Changes.record_deployment(scope,
      type: type,
      subject: "prices/" <> name,
      data: %{"price" => %{"model" => name}}
    )

    _failed = Resolution.refresh(wardrik, :all)
    :ok
  end
end
