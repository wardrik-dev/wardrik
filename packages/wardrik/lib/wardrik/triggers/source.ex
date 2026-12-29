defmodule Wardrik.Triggers.Source do
  @moduledoc """
  Lets a trigger watch anything your code can check, such as a price, a database query or an API,
  and ask the agent only when it changes.

  `Wardrik.Triggers.Feed` is a built-in source. [Triggers](triggers.md) introduces triggers.

  A source adds a key to triggers. For example, `Wardrik.Triggers.Feed` adds `feed`. Each time
  the trigger's clock runs, it polls the source. When the poll finds something new, the trigger asks
  the agent with its prompt, followed by the text the poll returned. That text is labelled as
  outside content, so the agent's policy treats it as it treats anything read from outside.

  This example source watches a JSON price at a URL. It uses `Req`.

      defmodule MyApp.PriceWatch do
        @behaviour Wardrik.Triggers.Source

        @impl true
        def key(_opts), do: "price"

        @impl true
        def decode(url, _opts) when is_binary(url), do: {:ok, url}
        def decode(_value, _opts), do: {:error, "price is a URL"}

        @impl true
        def encode(url, _opts), do: url

        @impl true
        def poll(%Wardrik.Triggers.Source.Poll{settings: url, kept: kept}, opts) do
          case Req.get(url, opts) do
            {:ok, %{status: 200, body: %{"price" => price}}} -> compare(price, kept)
            {:ok, %{status: status}} -> {:error, "the price answered \#{status}"}
            {:error, error} -> {:error, Exception.message(error)}
          end
        end

        defp compare(price, %{"price" => price} = kept), do: {:nothing_new, kept}
        defp compare(price, nil), do: {:nothing_new, %{"price" => price}}

        defp compare(price, %{"price" => was}),
          do: {:new, "The price went from \#{was} to \#{price}.", %{"price" => price}}
      end

  Give the source to Wardrik in your configuration:

      config :my_app, MyApp.AgentRuntime, triggers: [sources: [{MyApp.PriceWatch, []}]]

  An agent's trigger can then poll it:

      %{"every" => "1h", "price" => "https://shop.test/price.json", "prompt" => "Tell me why."}

  ## How polling behaves

    * A trigger polls at most one source, and needs `every`. A trigger with `at` or `webhook`
      polls nothing.
    * Each run happens once in a cluster, so each run polls the source once.
    * The first poll of a trigger gets `nil` as its `kept`. Each later poll gets what the previous
      poll returned to keep. Wardrik stores it as JSON with the trigger after every poll.
    * A poll that returns `{:error, why}` logs `why`, keeps the previous `kept`, and reports the
      run as `failed`. The next run polls again.
    * Removing a source from the configuration stops the triggers that poll it. Wardrik keeps
      them and logs that they don't run. An agent whose definition names the source refuses
      messages until the source is given again or the trigger is removed.

  Use `Wardrik.Triggers.Feed` as a complete example of a source.
  """

  @typedoc "What a poll keeps for the next poll of the same trigger, in JSON."
  @type kept() :: Wardrik.Format.json()

  @doc "Returns the trigger key the source reads, such as `\"feed\"`."
  @callback key(opts :: keyword()) :: String.t()

  @doc """
  Reads the source's settings from the value under its key. Returns `{:error, why}` when the
  value isn't valid.
  """
  @callback decode(value :: Wardrik.Format.json(), opts :: keyword()) ::
              {:ok, term()} | {:error, String.t()}

  @doc "Returns `settings` as the value to keep under the source's key."
  @callback encode(settings :: term(), opts :: keyword()) :: Wardrik.Format.json()

  @doc """
  Checks the source, with the trigger's settings and what the previous poll kept, in a
  `Wardrik.Triggers.Source.Poll`.

    * `{:new, text, kept}` - asks the agent, with `text` after the trigger's prompt.
    * `{:nothing_new, kept}` - asks nothing.
    * `{:error, why}` - asks nothing, and the run fails. The last `kept` stays.
  """
  @callback poll(poll :: Wardrik.Triggers.Source.Poll.t(), opts :: keyword()) ::
              {:new, String.t(), kept()} | {:nothing_new, kept()} | {:error, String.t()}
end
