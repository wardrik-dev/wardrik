defmodule WardrikGateway.Settings do
  @moduledoc false

  @limit NimbleOptions.new!(
           requests_per_minute: [type: :pos_integer, doc: "Calls a minute."],
           tokens_per_minute: [type: :pos_integer, doc: "Input and output tokens a minute."]
         )

  @doc "Returns the schema of the gateway's settings, which can name `endpoints` as models."
  @spec schema([String.t()]) :: NimbleOptions.t()
  def schema(endpoints) do
    NimbleOptions.new!(
      endpoints: [
        type: {:list, :string},
        default: [],
        doc: """
        The names of the endpoints that agents' `:model` can name, from Wardrik's `:endpoints`. The
        other settings can name an endpoint wherever they name a model or a provider.
        """
      ],
      fallbacks: [
        type: {:custom, __MODULE__, :fallbacks, [endpoints]},
        default: %{},
        doc: """
        Models to call, in order, when a call to the key's model fails or the model is
        full.
        """
      ],
      max_concurrency: [
        type: {:custom, __MODULE__, :max_concurrency, [endpoints]},
        default: %{},
        doc: """
        The most concurrent calls to each model, by model. A call to a full model goes
        to the next model in `fallbacks` at once, and waits only while no model can take it.
        Models not listed are unlimited.
        """
      ],
      max_per_provider: [
        type: {:or, [:pos_integer, {:in, [:infinity]}]},
        default: :infinity,
        doc: """
        The most concurrent calls to any one provider, over all its models. A call to a full
        provider does as a call to a full model does. Your HTTP client needs as many
        connections for each provider's host.
        """
      ],
      limits: [
        type: {:custom, __MODULE__, :limits, []},
        default: %{},
        doc: """
        `requests_per_minute` and `tokens_per_minute`, by provider, such as `"anthropic"`.
        Providers not listed are unlimited.
        """
      ],
      breaker: [
        type: :keyword_list,
        default: [],
        doc: "When a model is skipped.",
        keys: [
          failures: [type: :pos_integer, default: 5, doc: "Failures that open it."],
          within: [
            type: :non_neg_integer,
            default: 30_000,
            doc: "Milliseconds the failures fall within."
          ],
          open_for: [
            type: :non_neg_integer,
            default: 30_000,
            doc: "Milliseconds before one call is let through to test the model."
          ]
        ]
      ],
      wait: [
        type: :non_neg_integer,
        default: :timer.minutes(10),
        doc: "The longest a call waits, in milliseconds, for room or for a model to come back."
      ]
    )
  end

  @doc "Returns the settings `opts` give. Raises `NimbleOptions.ValidationError` on a bad one."
  @spec new!(keyword()) :: map()
  def new!(opts) do
    schema =
      opts
      |> Keyword.get(:endpoints, [])
      |> schema()

    opts = NimbleOptions.validate!(opts, schema)

    %{
      fallbacks: opts[:fallbacks],
      max_concurrency: opts[:max_concurrency],
      max_per_provider: opts[:max_per_provider],
      limits: opts[:limits],
      breaker: Map.new(opts[:breaker]),
      wait: opts[:wait]
    }
  end

  @doc false
  @spec fallbacks(term(), [String.t()]) ::
          {:ok, %{String.t() => [String.t()]}} | {:error, String.t()}
  def fallbacks(fallbacks, endpoints) when is_map(fallbacks) do
    Enum.reduce_while(fallbacks, {:ok, %{}}, fn
      {model, rest}, {:ok, done} when is_binary(model) and is_list(rest) ->
        case specs([model | rest], endpoints) do
          {:ok, [model | rest]} -> {:cont, {:ok, Map.put(done, model, rest)}}
          error -> {:halt, error}
        end

      {model, _rest}, _done ->
        {:halt, {:error, "#{inspect(model)}'s fallbacks are a list of models"}}
    end)
  end

  def fallbacks(other, _endpoints),
    do: {:error, "fallbacks is a map of models, got: #{inspect(other)}"}

  @doc false
  @spec max_concurrency(term(), [String.t()]) ::
          {:ok, %{String.t() => pos_integer()}} | {:error, String.t()}
  def max_concurrency(max_concurrency, endpoints) when is_map(max_concurrency) do
    Enum.reduce_while(max_concurrency, {:ok, %{}}, fn
      {model, most}, {:ok, done} when is_binary(model) and is_integer(most) and most > 0 ->
        case specs([model], endpoints) do
          {:ok, [model]} -> {:cont, {:ok, Map.put(done, model, most)}}
          error -> {:halt, error}
        end

      {model, most}, _done ->
        {:halt,
         {:error,
          "max_concurrency of #{inspect(model)} is a positive integer, got: #{inspect(most)}"}}
    end)
  end

  def max_concurrency(other, _endpoints),
    do: {:error, "max_concurrency is a map of models, got: #{inspect(other)}"}

  @doc false
  @spec limits(term()) :: {:ok, %{String.t() => keyword()}} | {:error, String.t()}
  def limits(limits) when is_map(limits) do
    Enum.reduce_while(limits, {:ok, %{}}, fn {provider, limit}, {:ok, done} ->
      case NimbleOptions.validate(limit, @limit) do
        {:ok, limit} -> {:cont, {:ok, Map.put(done, to_string(provider), limit)}}
        {:error, error} -> {:halt, {:error, "#{provider}: #{Exception.message(error)}"}}
      end
    end)
  end

  def limits(other), do: {:error, "limits is a map of providers, got: #{inspect(other)}"}

  defp specs(models, endpoints) do
    found = Enum.map(models, &{&1, find_spec(&1, endpoints)})

    case List.keyfind(found, :error, 1) do
      nil -> {:ok, Enum.map(found, fn {_model, {:ok, spec}} -> spec end)}
      {unknown, :error} -> {:error, "#{inspect(unknown)} isn't a model the catalog knows"}
    end
  end

  defp find_spec(model, endpoints) do
    if model in endpoints, do: {:ok, model}, else: find_catalog_spec(model)
  end

  defp find_catalog_spec(model) do
    case ReqLLM.model(model) do
      {:ok, model} -> {:ok, LLMDB.Model.spec(model)}
      {:error, _reason} -> :error
    end
  end
end
