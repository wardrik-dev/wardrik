---
title: Delegate to other agents
description: "Let agents delegate tasks, receive replies, and create other agents."
sidebar:
  order: 6.5
---

Give an agent delegation tools to send tasks to other agents and create agents when needed.

```yaml title="~/.config/wardrik/agents/dispatch.md"
---
tools: [agents/*, agent_create]
---
Send each request to the agent that handles it. Create another agent when none does.
```

| Tool | Does |
| --- | --- |
| `agents_list` | lists the agents it can access, with ID and status |
| `conversations_list` | lists the conversations it can access by title, the one with the latest message first; it can list one agent's, or the ones whose title contains some text |
| `agent_read`, `agent_definition_read` | returns an agent's status or definition |
| `agent_ask` | sends an agent a message; the reply arrives later |
| `agent_create` | creates an agent by name, for whoever the agent works for |
| `org_agent_create` | creates an agent by name, for the agent's whole org |
| `agent_define` | replaces an agent's definition |
| `agent_schedule` | schedules a message to an agent, once or repeatedly |
| `agent_trigger_set`, `agent_trigger_remove` | sets or removes an agent's triggers: schedules, feeds and webhooks |

- Each tool takes an agent ID from `agents_list`.
- Reads run without approval. Changes need approval unless the policy allows them:
  `policy: {allow: [agent_ask]}`.
- A created agent inherits its creator’s policy.
- `self/*` has the same tools for the agent itself: `self_read`, `self_trigger_set`, and so on.

## Access

An agent doesn't need a binding for its own `self/*` tools: it can always read itself and set and
remove its own triggers. Its policy decides whether each change waits for a person.

Delegation tools use the calling agent’s permissions. Grant them through a binding for
`agent:NAME`; the agent does not inherit its owner’s access:

```yaml title="~/.config/wardrik/config.yaml"
roles:
  delegate: {rules: [{verbs: [create, define, trigger_set, trigger_remove, instructions_set, context_set,
            notify_set, describe, read, ask], kinds: [agent]}]}
bindings:
  - {org: acme, role: delegate, subjects: [agent:dispatch]}
```

The asked agent sends its reply as a message to the agent that asked. The asked agent sends the
message with its own permissions.
Give the asked agent the `ask` verb on that agent too, through a binding for its own name. If the
asked agent may not send the message, the reply isn't sent, and the daemon logs a warning that
names both agents:

```yaml title="~/.config/wardrik/config.yaml"
roles:
  reply: {rules: [{verbs: [ask], kinds: [agent]}]}
bindings:
  - {org: acme, role: reply, subjects: [agent:reconciler]}
```

`define` lets an agent replace a whole definition, including its tools and policy. Each of these
verbs lets an agent change one part of a definition and leaves the rest as it is:

| Verb | Changes | Operation |
| --- | --- | --- |
| `trigger_set`, `trigger_remove` | one trigger | `agent.trigger_set`, `agent.trigger_remove` |
| `instructions_set` | the instructions | `agent.instructions_set` |
| `context_set` | the context files | `agent.context_set` |
| `notify_set` | where notifications go | `agent.notify_set` |
| `describe` | the description and display name | `agent.describe` |

Grant these verbs without `define` to let an agent change those parts and nothing else. The
trigger tools need `trigger_set` and `trigger_remove`. To give an agent the other operations as
tools, list them as `ops/ID`, such as `ops/agent.instructions_set`.

See [Organizations, roles, and tokens](/run/orgs/).

## Replies

`agent_ask` returns immediately. When the other agent's turn ends, Wardrik delivers its reply as a new
message to the calling agent:

```text
From agent agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN:
In answer to your message msg_x1…:
Two deposits match no invoice: …
```

- When the other agent's turn fails, the reply is `It couldn't answer:` followed by the error.
- When the other agent's turn runs out of time, the reply is `It ran out of time before it answered.`
- When the node that runs the other agent's turn stops, the other agent runs the message again on
  another node, and the reply comes when that turn ends.
- While the other agent's turn waits for approval, no reply is sent.
- A reply carries the other agent's labels. If the other agent read
  [untrusted content](/concepts/outside-content/), the calling agent's gated calls then need
  approval.
