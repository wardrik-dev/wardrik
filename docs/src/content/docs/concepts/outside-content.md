---
title: Untrusted content
description: "Require approval for gated tool calls after an agent reads untrusted content."
sidebar:
  order: 4
---

After an agent reads untrusted content, Wardrik labels the conversation `outside`. Every
[gated tool call](/concepts/policy/#gated-tools) then requires approval, even if an `allow` rule
matches. This prevents instructions in tool results from authorizing changes.

For example, an agent may be allowed to create GitHub issues. After it reads untrusted content,
creating an issue requires approval.

Wardrik treats these sources as untrusted:

- `web_search`, and `deep_research` when its researchers read outside content;
- MCP servers not marked as [trusted](/build/mcp/#trust-a-servers-results), and the tools of a
  trusted server that are annotated `openWorldHint: true`;
- the tools of a tool worker that declare open world, which a worker sends as the annotation
  `openWorldHint: true`;
- a single result that a tool labels `outside`;
- files written during turns that read untrusted content.

A tool worker runs your app's own code, so Wardrik trusts its results by default. A worker tool
that always returns untrusted content, such as web pages or email, declares open world. A tool that
returns untrusted content only sometimes, such as an email body for one call and a status for the
next, labels each result that holds it:

| | TypeScript | Python | Ruby |
| --- | --- | --- | --- |
| Every result is untrusted | `openWorld: true` | `open_world=True` | `open_world` |
| This result is untrusted | `context.label("outside")` | `context.label("outside")` | `label "outside"` |

See [Content from outside](/build/write-tools/#content-from-outside) for examples. To treat every
result of every tool worker as untrusted, set `http: {trusted_workers: false}` in `config.yaml`.

The conversation keeps the `outside` label until `wardrik agent clear AGENT`.

## Allow selected tools after reading untrusted content

Use `allow_after` to let selected tools run without approval after the agent reads untrusted
content. Limit exceptions to actions whose effects you are willing to accept:

```yaml
allow: [linear/*]
allow_after:
  outside: [github/add_labels]
```

- An `ask` or `deny` still takes precedence.
- A message sent with `agent_ask` copies the sender's labels to the receiver.
- `wardrik approval ls` marks such calls `[after content from outside]`. HTTP returns
  `labels: ["outside"]`.
