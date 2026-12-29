defmodule Wardrik.Search.Request do
  @moduledoc """
  One search, as a `Wardrik.Search` backend gets it.

  [Tools](tools.md) introduces tools.

    * `:query` - what to search for.
    * `:count` - how many results to consider, from 1 to 50.
    * `:max_tokens` - about how many tokens all the results may take, from 1,024 to 32,768.
    * `:published` - a `Date.Range` that the results were published in, or `nil` for any time.
    * `:context` - the `Wardrik.Context` of the call, such as for the agent's own keys.

  A backend can ignore a field that its provider has no equivalent for.
  """

  alias Wardrik.Context

  @default_count 10
  @default_max_tokens 4_096
  @periods %{"pd" => 1, "pw" => 7, "pm" => 31, "py" => 365}
  @between ~r/\A(\d{4}-\d{2}-\d{2})to(\d{4}-\d{2}-\d{2})\z/

  @enforce_keys [:query, :count, :max_tokens, :published, :context]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          query: String.t(),
          count: 1..50,
          max_tokens: 1_024..32_768,
          published: Date.Range.t() | nil,
          context: Context.t()
        }

  @doc "Returns the schema of the arguments that an agent gives a search tool."
  @spec schema() :: keyword()
  def schema do
    [
      query: [type: :string, required: true, doc: "A search query for what you want to know"],
      count: [
        type: {:in, 1..50},
        doc:
          "How many results to consider, 10 unless set. 5 for a simple fact, 20 or more for research."
      ],
      freshness: [
        type: {:in, ["pd", "pw", "pm", "py"]},
        doc:
          ~s("pd" the past day, "pw" week, "pm" month, "py" year. Leave it out for pages of any age.)
      ],
      published_between: [
        type: :string,
        doc:
          ~s(Only pages published in a window, such as "2025-01-01to2025-06-30". Prefer freshness unless the dates matter.)
      ],
      max_tokens: [
        type: {:in, 1_024..32_768},
        doc:
          "About how many tokens the whole result may take, 4096 unless set. Raise it only for research."
      ]
    ]
  end

  @doc """
  Reads a search tool's arguments in the context of its call. Returns `{:error, message}` for both `:freshness` and
  `:published_between`, or for a `:published_between` that isn't two dates in order.
  """
  @spec read(map(), Context.t()) :: {:ok, t()} | {:error, String.t()}
  def read(args, context) do
    with {:ok, published} <- read_published(args) do
      {:ok,
       %__MODULE__{
         query: args.query,
         count: Map.get(args, :count, @default_count),
         max_tokens: Map.get(args, :max_tokens, @default_max_tokens),
         published: published,
         context: context
       }}
    end
  end

  defp read_published(%{freshness: _freshness, published_between: _between}),
    do: {:error, "Give freshness or published_between, not both."}

  defp read_published(%{freshness: period}) do
    today = Date.utc_today()
    first = Date.add(today, -Map.fetch!(@periods, period))
    {:ok, Date.range(first, today)}
  end

  defp read_published(%{published_between: between}) do
    with [first, last] <- Regex.run(@between, between, capture: :all_but_first),
         {:ok, first} <- Date.from_iso8601(first),
         {:ok, last} <- Date.from_iso8601(last),
         true <- Date.compare(first, last) != :gt do
      {:ok, Date.range(first, last)}
    else
      _unreadable ->
        {:error,
         ~s(published_between is "YYYY-MM-DDtoYYYY-MM-DD", such as "2025-01-01to2025-06-30".)}
    end
  end

  defp read_published(_args), do: {:ok, nil}
end
