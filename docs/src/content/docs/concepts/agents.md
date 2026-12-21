---
title: Agents
description: "Define agents, manage conversations, and recover work after a restart."
sidebar:
  order: 1
---

Define an agent’s instructions, model, tools, and permissions in a Markdown file. Wardrik saves
its conversations and execution state so it can resume after a restart or recover on another cluster node.

```markdown title="~/.config/wardrik/agents/triage.md"
---
description: Keeps notes on the incident queue.
tools: [files, linear/*]
policy: careful
---
You help the on-call engineer.
```

```sh
wardrik reload
wardrik ask triage "What changed today?"
```

## IDs and names

- The daemon generates each agent's ID, such as `agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN`.
- Agent names are unique within an organization (org). The file `triage.md` defines the agent `triage`.
- The `wardrik` command takes names. Pass `org/name` for an agent in another org.
- The HTTP API takes IDs: `GET /v1/agents/agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN`.

## Conversations

An agent can have multiple conversations, each with its own message history. For example, each Slack
thread is a conversation. Conversations share the agent’s configuration and files. Select one with `--conversation`:

```sh
wardrik ask triage "And now?" --conversation C1-1696.1234
```

Wardrik keeps a record of each conversation apart from the agent's main one. The record holds the
conversation's title, which is the start of its first message, who sent that message, and when the
first and latest messages arrived. The record outlives the conversation's events. Lists of agents
show each agent once, with a count of its conversations. To find a conversation, list them with
[`GET /v1/conversations`](/reference/http-api/#list-conversations), which puts the conversation
with the latest message first and can match words in the title.

### Private conversations

A conversation that a person starts is private to that person. This covers a conversation started
from the web chat, from the command line, from an app that acts for the person, or by a direct
message to the bot on a channel such as Slack. A conversation that starts in a room on a channel,
from a trigger, or from another agent is shared with everyone who may read the agent. An agent's
main conversation is always shared.

Only the people in a private conversation read its title, messages, timeline and events. Only they
send it messages or clear it. Everyone else who
may read the agent, admins included, sees what surrounds the conversation: that it exists, who
started it, its status, and its runs and their cost. They may cancel or stop it. A person who may
decide the agent's tool calls sees each call in it that waits for a decision, with the call's
arguments but without the rest of the conversation, and decides it.

An agent works for the person whose private conversation it is in. While it works there, its
tools also read that person's other private conversations, so it can find what the person said
before. Its answer goes back to that person alone. In a shared conversation, or one with more than
one person in it, the agent's tools read only shared conversations, so nothing private reaches the
others.

An app that embeds Wardrik can start a conversation for a person, such as a weekly report for
them. The conversation is private to that person from its first message. Only the app's own code
does this. No request over HTTP or MCP, and no agent, starts a conversation for someone else.

## Turns

A turn processes queued messages, runs tool calls, and produces a reply:

1. The agent receives the queued messages and calls the model.
2. It runs the model's tool calls, up to 8 in parallel.
3. It calls the model again with the results.
4. The turn ends when the model replies with no tool calls.

A tool call that needs approval pauses the turn until a person approves or denies it. See
[Approvals](/concepts/approvals/). `max_iterations`, `timeout` and `retries` limit a turn. See
[Agent files](/reference/agent-files/#keys).

```sh
wardrik agent cancel triage        # stop the turn and drop queued messages
wardrik agent kill triage call_1   # stop one tool call; the turn goes on
wardrik agent clear triage         # empty the history
```

## Status

`wardrik ls` shows each agent's status: `idle`, `running`, `parked` (waiting for approval),
`asleep` or `unreadable` (its saved state can't be read). `wardrik ls attention` lists parked and
unreadable agents. `wardrik agent show NAME` gives an unreadable agent's reason.

An agent that crashes too often in a short time is not restarted automatically.
`wardrik agent show NAME` shows it as `crashed`, with the kind of its last crash. Sending the agent
a message starts it again. `wardrik ls` shows a crashed agent as `asleep`.

## Sleeping

After 15 idle minutes, Wardrik stops the agent and keeps its saved state. A message, an approval,
or a new subscriber to the agent's events starts it again on an available node. Set `idle_timeout`
in seconds, or set it to `infinity` to keep the agent running.

## Changing and removing

- Edit the file, then `wardrik reload`. Conversations are kept.
- Delete the file, then `wardrik reload`, to remove the agent.
- `wardrik agent rm triage` removes an agent created through the HTTP API.
- Run `wardrik restart` after you change `config.yaml` or `policies/`.

## Durable runs

Wardrik saves each round of tool calls before executing it. After a restart, or a node failure in
a cluster, the agent resumes from the saved round. Completed calls replay their saved results.

- Calls that are safe to repeat run again: file reads, read-only MCP tools, and `readOnly` or
  `idempotent` worker tools.
- Any other call waits for approval, with the message "This call may have run, but its answer was
  lost."
- Each call has a stable `idempotencyKey`. Pass it to services that accept one.

```ts
wardrik.tool({
  name: "refund_order",
  input: z.object({ orderId: z.string() }),
  idempotent: true,
  run: ({ orderId }, { idempotencyKey }) =>
    stripe.refunds.create({ payment_intent: orderId }, { idempotencyKey }),
});
```

## Compaction

Before each model call, once the prompt reaches half of the context window, older messages are
summarised. A turn with many tool calls is compacted while it runs. See
[`compaction`](/reference/agent-files/#compaction).
