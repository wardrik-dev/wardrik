# WardrikGateway

**Rate limits, circuit breakers and model failover for [Wardrik](https://hexdocs.pm/wardrik) agents'
model calls.**

## Install

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_gateway, "~> 0.1.0"}
  ]
end
```

## Put the gateway in front of your models

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, [Start in IEx](https://hexdocs.pm/wardrik/readme.html#start-in-iex)
shows how to define `MyApp.AgentRuntime`.

Set the API key of each model provider that you name, then start the gateway before your runtime:

```elixir
children = [
  {WardrikGateway,
   name: MyApp.Gateway,
   fallbacks: %{"anthropic:claude-sonnet-4-5" => ["openai:gpt-5", "zai:glm-5.1"]},
   max_concurrency: %{"anthropic:claude-sonnet-4-5" => 20, "zai:glm-5.1" => 5},
   limits: %{"anthropic" => [requests_per_minute: 4000, tokens_per_minute: 400_000]}},
  {MyApp.AgentRuntime, middleware: [{WardrikGateway, MyApp.Gateway}]}
]
```

The runtime's `:middleware` wraps every agent's calls, so each agent's model calls go through the
gateway.

## How the gateway routes a call

- A model with an open breaker is skipped. The call goes to the next model in `fallbacks`.
- A call to a model at its `max_concurrency`, or to a provider at `max_per_provider`, goes to the
  next model in `fallbacks` at once.
- A call to a provider at its limit goes to the next model whose provider has room. If no provider has
  room, the call waits until one does.
- A call that no model can take waits. When a slot is free, the gateway gives the slot to the oldest
  waiting call that fits.
- A 429 delays calls to that provider for its `Retry-After`, or one second. It also counts towards
  the model's breaker, so the gateway also skips a model that always answers 429.
- A 5xx, a 529 or a timeout counts towards the model's breaker. The call goes to the next model.
- After a fallback, the rest of the turn uses the fallback.
- To name an endpoint in `fallbacks` or `max_concurrency`, list the endpoint's name in `:endpoints`.
- A call is delayed at most `:wait`, 10 minutes by default. Then
  [`WardrikCore.Retry`](https://hexdocs.pm/wardrik_core/WardrikCore.Retry.html) applies.

`configure/2` replaces the settings at runtime:

```elixir
WardrikGateway.configure(MyApp.Gateway, limits: %{"anthropic" => [requests_per_minute: 2000]})
```

See [benchmark results](https://github.com/wardrik-dev/wardrik/blob/main/extensions/wardrik_gateway/bench/README.md) for gateway overhead measurements.

## Limits

- Limits and `max_concurrency` are counted per node. On several nodes, divide each provider's
  quota and each model's `max_concurrency` between them.
- Fallbacks use the deployment's API key for their provider. Agent definitions can't set them.

## Related

- [Run Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) covers the runtime's options for model
  calls.
- [`Wardrik.Middleware`](https://hexdocs.pm/wardrik_core/Wardrik.Middleware.html) is the
  behaviour that this package implements.
- [Model gateway](https://docs.wardrik.tech/run/model-gateway/) explains how to set up the
  gateway in the daemon.

## License

Apache-2.0
