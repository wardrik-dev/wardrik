---
title: "Events"
description: "Agent event types, CloudEvent metadata, and payload fields."
sidebar:
  order: 6
---

Wardrik records agent activity as CloudEvents. You can replay stored events. Live events reach
you only while you are connected.

```json
{
  "specversion": "1.0",
  "id": "0192b7e4-6c1a-7d3e-9f00-1a2b3c4d5e6f",
  "source": "wardrik://acme-prod/agents/agt_01JF8X5RQ2",
  "type": "wardrik.run.completed",
  "subject": "agents/agt_01JF8X5RQ2",
  "time": "2026-10-22T09:00:04Z",
  "datacontenttype": "application/json",
  "dataschema": "urn:wardrik:schema:v1:run.completed",
  "sequence": "000000000042",
  "agent": "agt_01JF8X5RQ2",
  "conversation": "C1",
  "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  "data": {"run": {"id": "4bf92f3577b34da6a3ce929d0e0e4736"}, "messages": []}
}
```

- Read events with [`GET /v1/events`](/reference/http-api/#read-events) or `wardrik agent follow AGENT --json`.
- Every event is a CloudEvent. Event-specific fields are under `data`.
- **Live** events are streamed but never stored.
- `dataschema` names the JSON Schema of `data`. The schemas are in the `priv/v1/` directory of the
  `wardrik_protocol` package.

## Receive events at a URL

To receive the events of every agent as they happen, give the daemon a URL. Seal a secret that signs
each request, then save the URL on the dashboard's Settings page, with
[`wardrik config save`](/reference/cli/#daemon), or with [`config.save`](/reference/http-api/#settings):

```sh
openssl rand -hex 32 | wardrik vault put EVENTS_SECRET --for signing_secret
wardrik config show > settings.json
# add "events": {"url": "https://example.com/wardrik/events"} to settings.json
wardrik config save settings.json
```

```ts
import { Wardrik } from "@wardrik/sdk";

const wardrik = new Wardrik();
const { saved } = await wardrik.config.read();

await wardrik.config.save({
  ...saved,
  events: { url: "https://example.com/wardrik/events", types: ["wardrik.run.completed"] },
});
```

- Saving restarts Wardrik, which takes a few seconds.
- The daemon reads `EVENTS_SECRET` for each request, so a new secret works at once. Until the
  deployment holds one, requests fail and are retried as below.
- `types` limits the events that are sent. Without it, every stored event is.
- You can also set [`events`](/reference/config/#events) in `config.yaml`, which wins over the saved
  setting.

The daemon sends each batch of events as a `POST` request:

| Part | Value |
| --- | --- |
| Body | a JSON array of 1 to 100 CloudEvents |
| `content-type` | `application/cloudevents-batch+json` |
| `x-wardrik-signature` | `sha256=<hex>`, the HMAC-SHA256 of the raw body with the secret. Check it as you do for a [notice](/build/notices/#webhook-payload) |

- Return a `2xx` status once you have stored the events. The daemon waits 10 seconds for an answer.
- If a request fails, the daemon sends it again up to 6 times within about a minute. After that, it
  drops those events and logs how many it dropped.
- The same event can arrive twice. Use its `id` to ignore the second one.
- Each agent's events arrive in order. In a cluster, each node sends the events of the agents it
  runs.
- If the daemon stops, it doesn't send the events that were still waiting. To fill a gap, read the
  agent's events with [`GET /v1/events`](/reference/http-api/#read-events).
- Live events aren't sent.

## Envelope

| Field | Type | Description |
| --- | --- | --- |
| `specversion` | `"1.0"` | |
| `id` | string | a UUIDv7 |
| `source` | string | `wardrik://DEPLOYMENT/agents/AGENT`, or `wardrik://DEPLOYMENT/audit` for audit events |
| `type` | string | the event type, below |
| `subject` | string | the resource, such as `agents/AGENT` |
| `time`, `datacontenttype` | string | |
| `dataschema` | string | the schema of `data` |
| `sequence` | string | the event's position in the agent's log; only stored events have it |
| `agent` | string | the agent's ID |
| `conversation` | string | the conversation's ID; absent for the agent's main conversation |
| `traceparent`, `tracestate`, `parentspanid` | string | the W3C trace context; the trace ID is the turn's ID |
| `data` | object | the event's fields |

## Runs and messages

| Type | `data` | When |
| --- | --- | --- |
| `wardrik.run.started` | `run` | a turn started |
| `wardrik.run.completed` | `run`, `messages` | a turn completed with a reply |
| `wardrik.run.failed` | `run`, `error` | a turn ended without a reply |
| `wardrik.run.cancelled` | `run`, `dropped`, `kept`, `resolution`, `duration_ms` | a turn was cancelled; `resolution` is `stopped`, `killed`, `idle` or `abandoned` |
| `wardrik.run.interrupted` | `run`, `interrupts` | a turn paused for approval |
| `wardrik.run.resumed` | `run` | a paused turn resumed |
| `wardrik.run.deadline_exceeded` | `run`, `message_count` | a turn exceeded its `timeout` |
| `wardrik.run.rated` | `run`, `rating`, `rated_by` | a person rated a turn's reply `positive` or `negative`, such as with a chat app's feedback buttons |
| `wardrik.message.created` | `message`, `sender?`, `via?`, `trigger?` | a message was sent to the agent. `via` names what sent it for its sender, such as `{"channel": "slack"}`, `{"agent": id}`, `{"app": token_id}` or `{"declaration": name}`, and is absent when the sender asked directly. `trigger` is the name of the trigger that sent the message, if a trigger did. The run that answers the message lists its `id` in `run.message_ids` |
| `wardrik.message.started` | `message`, `request`, `provider?`, `decided` | a model call started. It starts before any budget checks it, so `decided.by` is always `default` |
| `wardrik.message.delta` | `message`, `delta` | text as it streams. **Live** |
| `wardrik.reasoning.delta` | `message`, `delta` | reasoning as it streams. **Live** |
| `wardrik.message.retrying` | `message`, `attempt`, `attempts`, `wait_ms`, `error` | a model call failed and will be retried |
| `wardrik.message.completed` | `message`, `status`, `duration_ms`, `response?`, `provider?`, `usage?`, `cost?`, `error?` | a model call returned (`ok`), failed (`error`) or was cancelled (`cancelled`). `response.model` and `provider.name` name the model that answered, which isn't the agent's if the model gateway moved the call to a fallback |
| `wardrik.evaluation.completed` | `model`, `status`, `duration_ms`, `answers?`, `questions?`, `usage?`, `cost?`, `error?` | a judge model decided about a tool call or a finished turn. `questions` holds each question's text under the name that `answers` uses. The event's `parentspanid` is the span of the call or turn that it judged |
| `wardrik.step.started` | `step` | a named step started |
| `wardrik.step.completed` | `status`, `duration_ms`, `error?` | a named step ended |
| `wardrik.activity.changed` | `activity` | the agent's activity changed. **Live** |

`?` marks a field that may be absent.

## Tool calls

| Type | `data` | When |
| --- | --- | --- |
| `wardrik.tool_call.started` | `tool`, `decided` | a tool call started. It starts before any policy checks it, so `decided.by` is always `default` |
| `wardrik.tool_call.decided` | `tool`, `decision`, `resources?`, `annotations?`, `labels?` | a policy allowed the call, refused it, or held it for a person. A held call that resumes with an answer isn't decided again. The event records the data the policy used: `tool.call.arguments`, `resources` (what the call acts on, such as file paths), `annotations` (the tool's annotations that are `true`, such as `read_only`) and `labels` (the labels of content the agent had read, such as `outside`) |
| `wardrik.tool_call.progress` | `tool`, `progress`, `total?` | a tool reported progress. **Live** |
| `wardrik.tool_call.retrying` | `tool`, `attempt`, `attempts`, `wait_ms`, `error` | a call that is safe to retry crashed or timed out, and will be retried |
| `wardrik.tool_call.completed` | `tool`, `status`, `replayed`, `error?`, `served_by?`, `cost?` | a tool call returned. `cost` is the cost that the tool reported, without any judge's cost |
| `wardrik.tool_call.denied` | `tool`, `reason`, `decided` | a call was denied without running |
| `wardrik.interrupt.resolved` | `interrupt`, `decision`, `reason?`, `note?`, `resolved_by?` | a pending call was approved or denied. `interrupt` has the interrupt's `id`, and the `tool_call_id` of the call it held. `decision` is `expired` when nobody answered within `approval_timeout` |
| `wardrik.call.killed` | `agent`, `call` | a running tool call was stopped |
| `wardrik.subagent.started` | `agent?`, `prompt` | a subagent started a task |
| `wardrik.subagent.progress` | `agent`, `tool`, `tool_calls` | a subagent started a tool call. **Live** |
| `wardrik.subagent.completed` | `agent?`, `message`, `duration_ms`, `tool_calls?`, `usage?`, `cost?` | a subagent returned |
| `wardrik.subagent.failed` | `agent?`, `error`, `duration_ms`, `tool_calls?`, `usage?`, `cost?` | a subagent failed |

## Agents and conversations

Request-triggered events may include `actor` (the caller) and `assumed_by` (the identity chain
used for the request).

| Type | `data` | When |
| --- | --- | --- |
| `wardrik.agent.defined` | `agent` | the definition was written |
| `wardrik.agent.spawned` | `agent`, `node` | the agent was started by a request |
| `wardrik.agent.started` | `agent`, `node`, `status`, `conversation?` | the agent started, restarted, or started on another node |
| `wardrik.agent.stopped` | `agent`, `node?`, `reason?` | the agent stopped; `reason` is `idle` when it stopped after `idle_timeout` |
| `wardrik.agent.moved` | `agent`, `node` | the agent was moved to another node |
| `wardrik.agent.cancelled` | `agent`, `resource?` | the agent's turn was cancelled and its queued messages were dropped |
| `wardrik.agent.cleared` | `agent` | the agent's conversation was cleared |
| `wardrik.agent.forgotten` | `agent`, `resource?` | the agent was removed |
| `wardrik.agents.reloaded` | `nodes` | the agent files were reloaded |
| `wardrik.config.saved` | `config.changed` | the deployment's settings were saved; `changed` lists those that changed |
| `wardrik.conversation.cleared` | `messages_before` | the conversation was cleared |
| `wardrik.conversation.compacted` | `messages_before`, `messages_after`, `tokens_before`, `tokens_after` | older history was summarised |
| `wardrik.trigger.set` | `agent`, `trigger` | a trigger was set |
| `wardrik.trigger.removed` | `agent`, `trigger` | a trigger was removed |
| `wardrik.trigger.paused` | `agent`, `trigger`, `reason` | a trigger was paused. `reason` is `requested` when someone paused it, or `failures` when it failed too often. The event is written to the audit log and to the agent's events |
| `wardrik.trigger.resumed` | `agent`, `trigger` | a paused trigger was resumed. The event is written to the audit log and to the agent's events |
| `wardrik.file.written` | `agent`, `file` | a person or app wrote one of the agent's files, or the agent wrote a digest |
| `wardrik.file.removed` | `agent`, `file` | a person or app deleted one of the agent's files |
| `wardrik.notice.held` | `agent`, `probability`, `send` | a judge kept a finished turn's answer from reaching the agent's notify targets |
| `wardrik.trigger.fired` | `trigger`, `status` | a trigger ran; `status` is `asked`, `nothing_new`, `unmatched`, `busy`, `no_agent`, `missed` or `failed` |
| `wardrik.room.bound` | `channel`, `room`, `agent`, `answers` | a chat room was bound to an agent. `answers` is `mentions` or `everything` |
| `wardrik.room.unbound` | `channel`, `room` | a chat room was unbound |
| `wardrik.events.dropped` | `after`, `oldest` | the log was trimmed past your cursor. Only your stream receives this event, and it is never stored |

## Daemon changes

These events are written to the audit log and may include `actor` and `assumed_by`.
The `owner` field identifies an organization (`acme`), user (`acme/@jon`), or `deployment`.

| Type | `data` |
| --- | --- |
| `wardrik.secret.stored`, `wardrik.secret.removed` | `secret`, `owner?` (absent for deployment secrets) |
| `wardrik.server.added`, `wardrik.server.removed` | `server`, `owner` |
| `wardrik.notify_target.added`, `wardrik.notify_target.removed` | `notify_target`, `owner` |
| `wardrik.computer.saved`, `wardrik.computer.removed` | `computer` (its `name`), `owner` |
| `wardrik.api.saved`, `wardrik.api.removed` | `api` (its `name`), `owner` |
| `wardrik.channel.saved`, `wardrik.channel.removed` | `channel` (its `name`), `owner` |
| `wardrik.policy.saved`, `wardrik.policy.removed` | `policy` (its `name`), `owner` |
| `wardrik.workflow.saved`, `wardrik.workflow.removed` | `workflow` (its `name`), `owner` |
| `wardrik.suggestion.made`, `wardrik.suggestion.decided` | `suggestion` (its `name`, `title` and `status`), `owner`, `made_by` |
| `wardrik.knowledge.written`, `wardrik.knowledge.removed` | `file` (its `path`, and `version` when written), `owner` |
| `wardrik.price.saved`, `wardrik.price.removed` | `price` (its `model`) |
| `wardrik.provider.added`, `wardrik.provider.removed` | `provider`, `owner` |

Wardrik records `server.added`, `notify_target.added` and `provider.added` both when someone adds
the item and when someone replaces it.

## Shared types

| Type | Fields |
| --- | --- |
| `run` | `id` (the turn's W3C trace ID), `message_ids?`, `triggers?` (in `run.started`, the names of the triggers that sent its messages) |
| `message` | `id?`, `role?` (`system`, `user`, `assistant`, `tool`), `name?`, `parts` |
| `message_ref` | `id` |
| `part` | `type` (`text`, `reasoning`, `tool_call`, `tool_call_response`, `uri`, `file`, `blob`), `content?`, `id?`, `name?`, `arguments?`, `response?`, `modality?`, `mime_type?`, `uri?`, `file_id?`, `truncated?` |
| `tool` | `name`, `type?`, `call` (`id`, `arguments?`, `result?`, `idempotency_key?`, `truncated?`) |
| `interrupt` | `id`, `reason` (`tool_approval`, `model_approval`, `ceiling_approval`, `authorization`, `in_doubt`), `message`, `tool_call_id?`, `name?`, `labels?` |
| `decided` | `by` (`hook`, `person`, `default`, `ledger`, `timeout`), `hooks?` |
| `decision` | `effect` (`allow`, `ask`, `deny`), `cause` (`rule`, `no_rule`, `judge`, `label`), `message?`, `rule?` (the rule's pattern, as the policy writes it), `policy?` (the policy's name) |
| `error` | `type`, `message` |
| `usage` | `input_tokens?`, `output_tokens?`, `cache_read?`, `reasoning?`. `input_tokens` counts the whole prompt, and `cache_read.input_tokens` counts the part of it that the provider read from its cache |
| `cost` | `micro_usd` (1000000 is one dollar), `source` (`provider`, `catalog`, `tool`) |
| `principal` | `id`, `name?` |
| `assumed_by` | a list of `principal`, first to last |
| `served_by` | `id`, `name?` |
| `activity` | `doing` (the current activities, each with the type of the event that started it), `since`, `pending` |
| `spent` | `tokens` and `usd` spent today (UTC) |
| `duration_ms` | integer |

A value that would take more than 64 KiB of JSON, such as a tool call's `arguments` or `result` or a message part's `content`, is shortened, and `truncated` is `true`. Long strings are cut until the value fits, so short fields such as a path or an amount stay whole. A value that still doesn't fit, such as a very long list, becomes its JSON text cut at 64 KiB.
