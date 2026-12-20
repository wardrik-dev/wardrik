---
title: Send notifications
description: "Send Slack notifications or signed webhooks for pending approvals, failures, and completed turns."
sidebar:
  order: 7
---

Send notifications when an agent needs approval, fails, or completes a turn. Define destinations
in `config.yaml`, then select them in the agent’s `notify` setting:

```yaml title="~/.config/wardrik/config.yaml"
notify:
  targets:
    ops: {channel: slack, room: "#ops"}
    audit: {webhook: {url: https://hooks.example.com/wardrik, secret: "${WEBHOOK_SECRET}"}}
    assistant: {agent: assistant}
```

```yaml
# in an agent file
notify: ops                                         # parked and failed turns
notify: {to: [ops, audit], on: [parked, failed, finished]}
notify: {to: ["slack:#updates"], on: [finished]}    # a room, without a target
```

| `on` | Sent when |
| --- | --- |
| `parked` | a turn pauses for approval; in Slack each call has **Approve** and **Deny** |
| `failed` | a turn fails, with the error |
| `finished` | a turn nobody asked for completes, with the reply |

`on` defaults to `[parked, failed]`.

- `finished` is sent only for turns that a schedule, webhook, feed or another agent's notice
  started. When a person or agent asks for a turn, the reply goes to them, and no notice is sent.
- Turns started in Slack threads show replies, approvals, and failures in that thread, without
  a separate notification.
- Slack destinations use the workspace connected to the agent’s owner or organization.
- A target in `notify.targets` is available to the deployment's org. To make it available to
  another org, list it under `orgs.<org>.notify`.
- Notices are never sent to another org's room.
- When someone replies to a notice in Slack, the agent that sent the notice answers. See
  [Slack](/build/slack/).

## Report to an agent

An `agent` target sends each notice to that agent as a message. The receiving agent decides how to
answer, and its own `notify` setting decides what people hear. This configuration sends workers'
answers to one assistant, and approvals and failures to people:

```yaml title="~/.config/wardrik/config.yaml"
notify:
  targets:
    me: {channel: slack, room: U012AB3CD}
    assistant: {agent: assistant}
defaults:
  notify:
    - {to: [me], on: [parked, failed]}
    - {to: [assistant], on: [finished]}
```

- The target names an agent in the same org as the agent that sends the notice.
- You can also save `defaults.notify` while Wardrik runs, on the dashboard's Settings page or with
  `wardrik config save`. A saved route has `to` and `on`. A route with a `judge` goes in
  `config.yaml`.
- `conversation` delivers the notices to a separate conversation of the receiving agent, so they
  don't mix with people's messages: `assistant: {agent: assistant, conversation: reports}`.
- The message starts with `From agent NAME (ID):` and keeps the labels of the conversation that
  sent the notice.
- An agent never notifies itself.
- An answer of `NO_REPLY` is not sent to any agent. See [Answer nothing](#answer-nothing).

## Answer nothing

When an agent answers `NO_REPLY`, Wardrik sends no notice for that turn. In a trigger's prompt,
tell the agent to answer `NO_REPLY` when a run finds nothing worth reporting:

```yaml
# in an agent file
notify: {to: [ops], on: [parked, failed, finished]}
triggers:
  - name: pulse
    every: 2h
    prompt: Check for failed runs. If there are none, answer NO_REPLY.
```

- The answer stays in the agent's history.
- `NO_REPLY` must be alone on the last line of the answer. Wardrik ignores code or bold
  formatting around it. If the agent writes notes above that line, they aren't sent either.
- An answer that mentions `NO_REPLY` anywhere else is sent.
- The answer is the text of the turn's last step. Text that the agent writes before a tool call
  is not part of the answer.
- `NO_REPLY` costs nothing extra and works with any model. To weigh whether an answer is worth
  sending, use a judge.

## Judge finished turns

A judge decides whether each finished turn's answer is sent. Use it for agents that run on
triggers, so people hear only what matters.

```yaml
# in an agent file
notify:
  to: [ops]
  on: [parked, failed, finished]
  judge:
    question: Would the owner want to hear this now, rather than in the next digest?
    send: 0.7
```

- The judge model reads the answer and the conversation's digest, and gives the probability of
  yes.
- The answer is sent at or above `send`. Otherwise it is held, and `wardrik.notice.held` is
  written to the audit log with the probability.
- Parked and failed turns are always sent.
- If the judge can't answer, the answer is sent.
- Start with a high `send` and lower it as the agent earns trust.
- Each judge call is recorded as `wardrik.evaluation.completed`, with its answers and cost,
  whether the answer was sent or held. The cost counts toward the agent's spending. The default
  judge model needs `TYPESAFE_API_KEY`.
- Text in the answer can sway the judge. Use it to cut noise, not to keep secrets.

## Webhooks added at runtime

An org or user can add a webhook for their own agents:

```sh
echo "$SECRET" | wardrik vault put HOOK_SECRET --org acme --for signing_secret
wardrik notify save alerts --org acme --url https://hooks.acme.example/wardrik --secret HOOK_SECRET
```

Reference the webhook in an agent file with `notify: alerts`.

## Webhook payload

```json
{
  "event": "turn_parked",
  "agent": "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN",
  "name": "ops-watch",
  "conversation": null,
  "at": "2026-10-01T12:04:09.611Z",
  "calls": [
    {
      "id": "call_1",
      "name": "github__create_issue",
      "arguments": {"title": "Disk full on db-2"},
      "prompt": "This opens an issue on GitHub.",
      "authorization": false,
      "labels": ["outside"]
    }
  ],
  "reason": null,
  "text": null
}
```

With a `secret`, the body is signed as `x-wardrik-signature: sha256=<hex>`, the HMAC-SHA256 of the
raw body:

```js
import { createHmac, timingSafeEqual } from "node:crypto";

const expected = "sha256=" + createHmac("sha256", secret).update(rawBody).digest("hex");
const ok =
  signature.length === expected.length &&
  timingSafeEqual(Buffer.from(expected), Buffer.from(signature));
```

## Details

- `event` is `turn_parked`, `turn_failed` or `turn_finished`, also sent as the `x-wardrik-event`
  header.
- `name` is the agent's `display_name`, or its name in `agents/` or the API. `conversation` is
  `null` for the agent's main conversation.
- In Slack, a notice shows the agent's name, with its ID in small text. The Slack message
  carries this payload as its metadata.
- Delivery is at least once. Deduplicate by `agent`, `event` and `at`.
- The signature covers the body only. Use `at` to reject replays.
- Wardrik retries transient failures. `notify.retries` sets the attempts and the longest wait.
- A webhook added at runtime must be `https` at a public address.
