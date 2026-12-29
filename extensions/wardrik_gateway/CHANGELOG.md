# Changelog

## Unreleased

## 0.1.6 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next.

## 0.1.5 (2026-12-29)

- The documentation starts with what the package does, without a notice about incomplete examples.

## 0.1.4 (2026-12-28)

- Calls that wait for a full provider or model no longer slow the gateway down, so replies wait their
  turn when a node has more work than `max_per_provider` allows. Before, thousands of waiting calls
  kept the gateway so busy that new turns failed after 5 seconds.

## 0.1.3 (2026-12-28)

- The package description and the `rate_limits` option doc read more plainly.

## 0.1.2 (2026-12-26)

- `endpoints` lists the names of the endpoints that agents use as models. `fallbacks` and
  `max_concurrency` can name those endpoints. Before, the gateway refused to start with an
  endpoint's name in either setting.

## 0.1.1 (2026-12-16)

- `max_per_provider`: the most concurrent calls to any one provider, over all its models. Calls over
  it go to a fallback, or wait their turn. Unlimited unless set.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.5 (2026-12-11)

- A 429 counts towards the model's breaker, as well as holding its provider. A model that always
  answers 429, such as one the account can't use, opens its breaker and is skipped. Before, every
  call tried it, and its 429 held every model of that provider for a second.

## 0.1.0-rc.4 (2026-12-09)

- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.3 (2026-11-30)

- `max_concurrency`: the most concurrent calls to each model. A call to a full model goes to the
  next model in `fallbacks` at once, and waits only while no model can take it. A freed slot goes
  to the oldest waiting call it fits.
- A call to a provider at its limit goes to the next model with room before it waits.
- `[:wardrik_gateway, :overflow]` telemetry; `[:wardrik_gateway, :limited]` counts time waiting
  for a slot.

## 0.1.0-rc.2 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8, whose modules tools and middleware are written with are
  named under `Wardrik`.

## 0.1.0-rc.1

- `WardrikGateway`: middleware for agents' model calls, with limits per provider, a breaker per
  model, and fallbacks by model.
- A call waits up to `:wait` for room or for a model to come back, then the agent's retries take
  over.
- `configure/2` changes the settings while it runs.
- `[:wardrik_gateway, :failover | :limited | :breaker_opened | :breaker_closed]` telemetry.
