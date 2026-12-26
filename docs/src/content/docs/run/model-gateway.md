---
title: Model gateway
description: "Rate limits, circuit breakers and model failover for every model call."
sidebar:
  order: 3
---

The model gateway routes requests, enforces provider rate limits, and switches models after
failures. By default, each model has a circuit breaker that temporarily skips it after repeated
failures. Rate limits, concurrency limits and fallback models are opt-in.

```yaml title="~/.config/wardrik/config.yaml"
models:
  gateway:
    fallbacks:
      anthropic:claude-sonnet-4-5: [openai:gpt-5, zai:glm-5.1]
    max_concurrency:
      anthropic:claude-sonnet-4-5: 20
      zai:glm-5.1: 5
    limits:
      anthropic: {requests_per_minute: 4000, tokens_per_minute: 400000}
```

- `fallbacks` and `max_concurrency` are keyed by model. `limits` is keyed by provider.
  All three can name an [endpoint](/reference/config/#models) by its name.
- When a model’s circuit breaker is open, Wardrik skips it and tries the next configured fallback.
- A call to a model at its `max_concurrency`, or to a provider at `max_per_provider`, goes to the next
  fallback at once.
- A call to a provider at its limit goes to the next fallback whose provider has room. With none,
  it's delayed until the provider has capacity.
- A call that no model can take waits. A freed slot goes to the oldest waiting call it fits.
- An HTTP 429 response pauses requests to the provider for `Retry-After`, or for one second if
  the header is absent.
- A 429 response also counts toward the model's circuit breaker. A model that always answers 429,
  such as a model your plan doesn't include, is skipped like a failing model.
- Server errors (HTTP 5xx) and timeouts count toward the circuit breaker, and the call goes to the next fallback.
- After a call goes to a fallback, the rest of the turn uses the fallback model.
- A call is delayed at most `wait`. Then the agent's [`retries`](/reference/agent-files/#retries)
  apply.
- Fallbacks use the deployment's API key for their provider.

## Gateway overhead

| Concurrent callers | Calls per second | Time per call |
| --- | --- | --- |
| 100 | 299,000–339,000 | 3.0–3.3 µs |
| 1,000 | 254,000–290,000 | 3.4–3.9 µs |
| 5,000 | 160,000–214,000 | 4.7–6.2 µs |

Gateway overhead per model call on a 32-thread AMD Ryzen AI Max+ 395.

- Limits and `max_concurrency` are counted per node. In a [cluster](/run/cluster/), divide each
  provider's quota and each model's `max_concurrency` between the nodes.
- Each node uses only its allocated quota. If most busy agents run on one node, that node waits at its
  limit even when other nodes have unused quota. [Spread agents](/run/cluster/#spread-agents) to even it out.
- When a node is lost, the cluster runs on the remaining nodes' shares until you raise them.
- Circuit breakers are local to each node, so failures on one node do not open another node’s breaker.
- A node makes up to 64 calls to one provider at the same time. To run more busy agents at once,
  raise `max_per_provider`, up to 1024.

## Settings

| Key | Default | Description |
| --- | --- | --- |
| `fallbacks` | `{}` | models to call, in order, by the model configured |
| `max_concurrency` | `{}` | most concurrent calls, by model; models not listed share `max_per_provider` |
| `max_per_provider` | `64` | most concurrent calls to any one provider, over all its models |
| `limits` | `{}` | `requests_per_minute` and `tokens_per_minute`, by provider |
| `breaker.failures` | `5` | failures that open a model's breaker |
| `breaker.within` | `30` | seconds the failures are counted over |
| `breaker.open_for` | `30` | seconds before one call is let through to test the model |
| `wait` | `600` | maximum seconds a call is delayed |

`wardrik reload` applies changes. You can also change these settings on the dashboard's
[Settings](/run/dashboard/#change-settings) page.
