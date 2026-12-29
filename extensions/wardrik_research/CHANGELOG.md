# Changelog

## Unreleased

## 0.1.3 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next.

## 0.1.2 (2026-12-29)

- The documentation starts with what the package does, without a notice about incomplete examples.

## 0.1.1 (2026-12-28)

- The `deep_research` tool's `topic` description and the moduledoc read more plainly.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.5 (2026-12-09)

- The docs show setup with Wardrik first.
- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.4 (2026-12-02)

- A failed angle of research is reported in plain words.
- Requires `wardrik_core` 0.1.0-rc.15.

## 0.1.0-rc.3 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8, whose modules tools and middleware are written with are
  named under `Wardrik`.

## 0.1.0-rc.2 (2026-11-02)

- Requires `wardrik_core` 0.1.0-rc.2.

## 0.1.0-rc.1 (2026-10-30)

- `deep_research`, a tool that splits a topic into angles, researches each in its own subagent at
  once, and combines the findings into one report.
- Five general angles, or your own with a prompt for each. The agent may pass its own for a single
  call.
- Researchers on the agent's model, middleware and tools. What they spend counts toward its
  budgets.
- What a researcher reads labels the answer, as if the agent had read it.
- `:max_concurrency`, `:timeout` and `:max_rounds`, to bound the researchers.
- Failed or timed-out angles listed in `"gaps"`, with the rest still combined.
- `wardrik.subagent.started`, `completed` and `failed` events for each researcher.
