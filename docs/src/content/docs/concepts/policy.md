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
- The daemon reads `policies/` at startup. Restart it after a change.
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
- Gated: `agent_create`, and the `agents/*` and `self/*` tools that change something.

```yaml
default: {read_only: allow, else: ask}   # by the tool's own read-only flag
```

`run_lua` is not read-only, because its code can call tools that write. With the `default` above,
each `run_lua` call needs approval. Add `allow: [run_lua]` to let scripts run without approval. The
policy still checks each tool call a script makes. See [Skills](/build/skills/#what-a-script-can-do).

## Presets

`wardrik init` asks how much agents may do without asking you. It writes the chosen preset to
`policies/<preset>.yaml` and sets `defaults.policy` in `config.yaml`. Edit the file to change the
rules.

| Preset | Runs without asking | Asks you | Refused |
| --- | --- | --- | --- |
| `careful` | reads, search, the agent's own files | every gated tool, such as making a worker or sending mail | |
| `balanced` | the above, and the assistant making, changing and asking its workers, even after outside content | gated tools that act outside Wardrik, such as sending mail or pushing code | deleting |
| `hands-off` | every call, even after outside content | | deleting |

- Each preset sets a budget of 2,000,000 tokens a day per agent.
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

Before you change a policy, see what the change would do to the calls an agent already made:

```sh
wardrik policy replay triage /tmp/careful.yaml
```

```
CALL     TOOL         WAS    NOW  BECAUSE
call_7   shell__exec  allow  ask  shell/*
41 would be decided the same.
```

Each call is decided again from what the log recorded: its arguments, the resources it acts on,
the labels of content the run had read, and the judge's answers. Budgets aren't replayed. See
[CLI › Policies](/reference/cli/#policies) and the
[HTTP API](/reference/http-api/#replay-tool-calls-with-an-edited-policy).

## Save a policy without a reload

The files in `policies/` change when you edit them and reload. To change a policy without a
reload, as from a script or an editor, save it instead:

```sh
wardrik policy save coding.yaml
```

- A saved policy belongs to an owner, such as your org. Its agents name it in their definitions, as
  `policy: coding`.
- Agents that name it use each save from their next turn.
- The names of the files in `policies/` stay theirs. To change `careful` without editing its file,
  save your edit as `careful-2`, and name `careful-2` in the agent's definition.

See [CLI › Policies](/reference/cli/#policies) and the
[HTTP API](/reference/http-api/#policies).
