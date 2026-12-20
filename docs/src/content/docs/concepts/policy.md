---
title: Policy
description: "A policy defines which tool calls run, which need approval, and which are denied."
sidebar:
  order: 2
---

Policies control which tool calls can run, which require approval, and which are denied.
Wardrik checks the policy before executing each call.

```yaml title="~/.config/wardrik/policies/careful.yaml"
allow: [web_search, linear/*]
ask:
  github/create_*: This opens an issue on GitHub.
deny: [shell/*]
```

Reference a policy by filename without `.yaml`, or define rules directly in the agent file:

```yaml
policy: careful
```

```yaml
policy:
  ask: [github/*]
  deny: [shell/*]
```

| Rules matching the call | Result |
| --- | --- |
| any `deny` | denied |
| any `ask` | needs approval |
| only `allow` | runs |
| none | `default`, which is `allow` unless set |

- The strictest rule wins: `deny`, then `ask`, then `allow`.
- A rule's message is shown to the approver, or returned to the model on a denial.
- The daemon reads `policies/` at startup. Run `wardrik restart` after a change.
- An org's policy (`orgs.<org>.policy` in `config.yaml`) also applies to every agent in the org.

## Writing rules

- `github/*` matches every tool of the MCP server named `github`.
- `*` matches any characters, including `/`.
- Parentheses match a call's target or its arguments.

```yaml
allow:
  - write_file(notes/*)
  - books/create_bill(amount < 100)
ask: [books/create_bill(amount >= 100)]
deny:
  email/send(to != *@example.com): Recipients must use the company domain.
```

- In YAML, put a rule with commas on its own line, not inside `[ ]`.

See all operators and patterns in [Policies › Patterns](/reference/policies/#patterns).

## Gated tools

Gated tools require explicit permission because they may change external state. A gated tool call
needs approval unless an `allow` rule matches it. `default: allow` doesn't allow gated tools. Under
`default: deny`, a gated tool call that no rule matches is denied.

- An MCP server's tools are gated unless the server marks them read-only. Set `gated:` on the
  server in `config.yaml` to override.
- A tool worker's tools are gated unless marked `readOnly`.
- Not gated: the file tools, `web_search`, `deep_research`, `run_lua`.
- Gated: `agent_create`, `org_agent_create`, and the `agents/*` and `self/*` tools that change
  something.

```yaml
default: {read_only: allow, else: ask}   # by the tool's own read-only flag
```

`run_lua` is not read-only, because its code can call tools that write. With the `default` above,
each `run_lua` call needs approval. Add `allow: [run_lua]` to let scripts run without approval. The
policy still checks each tool call a script makes. See [Skills](/build/skills/#what-a-script-can-do).

## Presets

`wardrik init` asks how much agents may do without asking you, and sets `defaults.policy` in
`config.yaml` to the preset you choose. The presets are built in, so each release can improve them.
To change one, save its rules in `policies/<preset>.yaml`, and the file replaces the built-in
preset. `wardrik policy ls` lists the presets with `config` in the `FROM` column.

| Preset | Runs without asking | Asks you | Refused |
| --- | --- | --- | --- |
| `careful` | reads, search, the agent's own files | every gated tool, such as making a worker or sending mail | |
| `balanced` | the above, and the assistant making, changing and asking its workers, even after outside content | gated tools that act outside Wardrik, such as sending mail or pushing code | deleting |
| `hands-off` | every call, even after outside content | | deleting |

- Each preset sets a budget of 2,000,000 tokens a day per agent.
- `balanced` and `hands-off` ask you before the assistant removes an agent, its history, a policy,
  a model price or a connection.
- Without a terminal, `init` chooses `balanced` unless `--set approvals=...` names another preset.

## Judges

A judge uses a model to assess a tool call. Its estimated probability of a “yes” answer determines
whether the call is allowed, requires approval, or is denied.

```yaml title="~/.config/wardrik/policies/books.yaml"
judge:
  model: typesafe:jev-latest
  questions:
    - question: Does this call send money to a person or an account outside the company?
      tools: [books/*, bank/*]
      ask: 0.3
      deny: 0.9
```

- `deny` and `ask` apply when the probability is at or above their threshold. `allow` applies when
  the probability is below its threshold.
- Start with approval and denial thresholds. Review real calls before adding an `allow` threshold.
- Set `TYPESAFE_API_KEY` for the default model.

See all judge settings in [Policies › Judges](/reference/policies/#judges).

A judge can also decide which finished turns reach people. See
[Notifications › Judge finished turns](/build/notices/#judge-finished-turns).

## Try an edit first

Before you change a policy, check which of an agent's past tool calls the change would affect:

```sh
wardrik policy replay triage /tmp/careful.yaml
```

```
CALL     TOOL         WAS    NOW  BECAUSE
call_7   shell__exec  allow  ask  shell/*
41 calls would get the same decision.
```

Wardrik decides each call again with the data it recorded for the call: the arguments, the
resources the call acts on, the labels of content the agent had read, and the judge's answers.
Budgets aren't replayed. See
[CLI › Policies](/reference/cli/#policies) and the
[HTTP API](/reference/http-api/#replay-tool-calls-with-an-edited-policy).

## Save a policy without a reload

To change a policy in `policies/`, edit its file and reload the daemon. To change a policy
without a reload, save it on the dashboard's Policies page, or, for example from a script, with
the CLI or the HTTP API:

```sh
wardrik policy save coding.yaml
```

- A saved policy belongs to an owner, such as your org. An agent uses it when the agent's
  definition sets `policy: coding`.
- Running agents that use the policy apply each saved version from their next turn.
- You can't save a policy with the same name as a file in `policies/`. To change `careful` without
  editing its file, save your version as `careful-2` and set `policy: careful-2` in the agent's
  definition.

See [CLI › Policies](/reference/cli/#policies) and the
[HTTP API](/reference/http-api/#policies).
