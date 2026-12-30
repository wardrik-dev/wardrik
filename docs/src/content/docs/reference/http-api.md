---
title: "HTTP API"
description: "HTTP routes, authentication, request fields, responses, and event streaming."
sidebar:
  order: 5
---

The daemon exposes a JSON API for agents, messages, approvals, and configuration.
Create an API token with `wardrik token create`, then set `WARDRIK_TOKEN` to the returned value. The
admin's [password](/reference/config/#password) works in place of a token.

```sh
export WARDRIK_URL=http://127.0.0.1:4747
curl $WARDRIK_URL/v1/agents -H "Authorization: Bearer $WARDRIK_TOKEN"
```

- One variable can carry both the URL and the token:

  ```sh
  export WARDRIK_URL=https://wdk_...@agents.example.com
  curl $WARDRIK_URL/v1/agents
  ```

  The token is the URL's password, with any name before it, such as
  `https://:wdk_...@agents.example.com`, or its name if it has no password. Clients send a URL's
  name and password as `Authorization: Basic`, and the daemon reads the token from it. The
  `wardrik` command and the SDKs read `WARDRIK_URL` the same way.
- The daemon listens on `127.0.0.1:4747`. Set [`http`](/reference/config/#http) in `config.yaml` to change it.
- Authenticated API routes take the token as `Authorization: Bearer <token>`, or in the URL before
  the `@`. Webhooks and chat apps authenticate with their integration secrets or signatures
  instead. See [`wardrik token create`](/reference/cli/#tokens).
- Bodies are JSON, up to 8 MB. Webhook and chat app routes accept bodies in any format.
- Responses include a `request-id` header. If the request includes one, the server returns the same value.
- `GET /v1/openapi.json` returns an OpenAPI 3.1 document for the agent routes. It doesn't cover
  the routes under `/v1/owners`, `/v1/connections`, `/v1/config`, `/v1/tokens` and `/v1/docs`, which this page
  describes.
- `POST /mcp` serves every route as an MCP tool. See [Manage from an MCP client](/run/mcp-clients/).
- See [Use the HTTP API](/build/http-api/) for a step-by-step guide.

## Errors

```json
{"error": {"type": "not_found", "message": "No agent runs under agt_01JF8X5RQ2."}}
```

| `type` | Status | When |
| --- | --- | --- |
| `invalid_request` | `400` | the input is malformed or invalid |
| `unauthorized` | `401` | the token is missing, unknown, revoked or expired |
| `forbidden` | `403` | the token isn't allowed to do this |
| `not_found` | `404` | the resource doesn't exist, or the token can't access it |
| `conflict` | `409` | the request conflicts with the current state, such as a call that is no longer pending, a busy agent, or an agent defined by a file |
| `internal` | `500` | the server failed because of a bug |
| `not_supported` | `501` | the server doesn't support the request |
| `unavailable` | `503` | a part of the server, such as the store, is unavailable or busy; retry after the seconds in the `Retry-After` header |

## IDs in paths

- `{agent}` is a daemon-generated agent ID: `agt_01JF8X5RQ2`. URL-encode it as one segment.
- `{owner}` is one URL-encoded segment: `acme` (an org), `acme%2F%40jon` (a user), or `deployment`.
- `?agents=` takes agent IDs, one per `agents=`. Without it, a route covers every agent the token
  can access. `/v1/events` and `/v1/events/head` require it.

### Conversations

An agent has many conversations. To target one, append `/conversations/{conversation}` to the agent path:

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/conversations/C1/messages \
  -H "Authorization: Bearer $WARDRIK_TOKEN" --json '{"content": "Hi"}'
```

These routes support the conversation path: read, clear (`DELETE .../conversations/{conversation}`),
messages, decisions, approve, deny, authorization, cancel, stop, events, timeline, runs,
policy_replay, calls, stop a call, and move.

- Clearing a conversation deletes its history. The conversation ID still accepts messages.
- In `openapi.json`, a conversation route has no `operationId`. Its `x-wardrik-operation` names the
  operation it serves, such as `agent.ask`.

## Agents

### List agents

`GET /v1/agents`

Lists the agents the token can access.

| Parameter | Type | Description |
| --- | --- | --- |
| `agents` | string, repeated | agent IDs to list |

```sh
curl $WARDRIK_URL/v1/agents -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"agents": [{"id": "agt_01JF8X5RQ2", "display_name": "Triage", "description": "Watches the incident queue.", "model": "anthropic:claude-sonnet-5", "status": "parked", "pending": 0, "node": "wardrik@box1", "conversations": 3, "last_message_at": "2026-12-20T14:09:52Z"}]}
```

Each agent is listed once. `display_name` is its name for people to read: its definition's
`display_name`, or else its name. It has `id`, `description`, `model`, `status`, `pending`, `node`,
`next_run` and `spent_today`. These fields are the same as in [Read an agent](#read-an-agent), with
these differences:

- `status` is the most pressing status of the agent's conversations: `unreadable`, then `parked`,
  `running`, `idle` and `asleep`.
- `pending` counts the queued messages in all its conversations.
- `conversations` counts its conversations, apart from its main one.
- `last_message_at` is when the latest message in any of its conversations arrived, or `null`.

The list has no names. [Find agents](#find-agents) lists an org's agents with their names and
owners.

### List conversations

`GET /v1/conversations`

Lists the conversations of the agents the token can access. The conversation with the latest
message comes first. An agent's main conversation isn't listed.

| Parameter | Type | Description |
| --- | --- | --- |
| `agent` | string | only this agent's conversations |
| `sender` | string | only the conversations whose first message this person sent, by their ID |
| `query` | string | only the conversations whose title contains this text, in any case |
| `after` | string | the `next` cursor of the previous page |
| `limit` | integer | how many to return, 50 by default and at most 500 |

```sh
curl "$WARDRIK_URL/v1/conversations?agent=agt_01JF8X5RQ2" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"conversations": [{"agent": "agt_01JF8X5RQ2", "id": "conv_4fq2m8x1k9d3t7wz", "title": "Set up GitHub for the release agent", "started_at": "2026-12-20T14:03:11Z", "last_message_at": "2026-12-20T14:09:52Z", "sender": {"id": "user_42"}, "status": "idle", "waiting": 0}], "next": null}
```

- `title` is the start of the first message.
- `sender` is who sent the first message, if Wardrik knows. `via` names what sent it for them,
  such as `{"channel": "slack"}`. Both are absent when unknown.
- `trigger` names the trigger that sent the first message, if one did.
- `status` is the conversation's own, and `waiting` counts its calls that wait for a person.

### Read an agent

`GET /v1/agents/{agent}`

Returns the agent's current status and activity.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2 -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{
  "agent": {"id": "agt_01JF8X5RQ2"},
  "status": "parked",
  "pending": 0,
  "activity": {
    "doing": [{"type": "wardrik.run.interrupted",
               "interrupts": [{"id": "toolu_01", "reason": "tool_approval", "message": "Open an issue?", "tool_call_id": "toolu_01"}]}],
    "since": "2026-10-22T09:00:00.000000Z",
    "pending": 0
  },
  "interrupts": [{"id": "toolu_01", "reason": "tool_approval", "message": "Open an issue?", "tool_call_id": "toolu_01"}],
  "cursor": "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"
}
```

| Field | Type | Description |
| --- | --- | --- |
| `display_name` | string | the agent's name for people to read: its definition's `display_name`, or its name |
| `description` | string | what the agent is for, from its definition |
| `model` | string | the model it runs on, from its definition or the deployment default |
| `channels` | array of strings | the chat channels it can reply in, from its definition |
| `status` | string | `idle`, `running`, `parked` (a call is pending approval), `asleep`, `unreadable` or `crashed` (the agent crashed too often and isn't restarted automatically) |
| `problem` | string | while `unreadable`, the reason its saved state can't be read; while `crashed`, the kind of its last crash |
| `crashed_at` | string | while `crashed`, when the agent last crashed |
| `node` | string or null | the node the agent runs on; `null` while it is asleep |
| `pending` | integer | messages queued behind the current one |
| `activity` | object | what the agent is doing; see [`activity`](/reference/events/#shared-types) |
| `interrupts` | array | calls pending approval |
| `cursor` | string | the current position in the agent's event log; pass it as `after` to read later events |
| `next_run` | string or null | when the agent's next clock trigger runs |
| `spent_today` | object | what the agent spent today |

### Define an agent

`PUT /v1/agents/{agent}`

Starts the agent with the definition. A running agent uses the new definition from its next turn.

The body is an [agent definition](/reference/agent-files/#keys). The daemon accepts only IDs that it
generated, so create the agent with [`POST /v1/owners/{owner}/agents`](#make-an-agent) first.

```sh
curl -X PUT $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2 -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"instructions": "You watch the incident queue.", "model": "anthropic:claude-sonnet-5", "tools": ["web_search"]}'
```

Returns the agent in the shape that [Read an agent](#read-an-agent) describes. An unsupported key returns `501`.

An invalid definition returns `400`, naming every problem at once: unknown tools, channels and
policies, unreadable triggers, and a model whose provider isn't known. A model that the catalog
doesn't list is accepted, because fine-tuned models and models behind a gateway may not be listed.

If the agent or one of its conversations has saved state that this release can't read, defining
the agent starts that state over. The response's `reset` lists each reset state and the reason.
Until the agent is defined again, messages to it return `409`.

### Read a definition

`GET /v1/agents/{agent}/definition`

Returns the current definition, and lists its tools that aren't available yet.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/definition -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"definition": {"instructions": "Answer customers' questions about their orders.", "tools": ["crm/*"]},
 "source": "runtime",
 "missing": ["crm/*"]}
```

| Field | Type | Description |
| --- | --- | --- |
| `definition` | object | the definition that was sent |
| `source` | string | `config` means that an [agent file](/reference/agent-files/) declares the agent, and only the file can change it. `runtime` means that the agent was defined through the API |
| `missing` | array | configured tools that are unavailable, such as tools from a disconnected MCP server |
| `next_runs` | object | when each trigger runs next, by trigger name; `null` for a webhook trigger |
| `last_runs` | object | when each trigger's last run ended, with its `status`, by trigger name; a trigger that hasn't run isn't listed |
| `paused` | object | the paused triggers, by name, each with `at` and `reason` (`requested` or `failures`) |

### Start an agent

`POST /v1/agents/{agent}/spawn`

Starts the agent.

```sh
curl -X POST $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/spawn -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"agent": {"id": "agt_01JF8X5RQ2", "status": "idle", "pending": 0}}
```

### Stop an agent

`POST /v1/agents/{agent}/stop`

Stops the agent and keeps its conversations. The next message starts the agent again.

```sh
curl -X POST $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/stop -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"agent": {"id": "agt_01JF8X5RQ2", "status": "asleep", "pending": 0}}
```

### Clear an agent's history

`DELETE /v1/agents/{agent}/conversation`

Clears the agent's history. The agent, its definition and its other conversations are kept. Returns
`409` while a turn is running or pending approval.

```sh
curl -X DELETE $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/conversation -H "Authorization: Bearer $WARDRIK_TOKEN"
```

Returns the agent in the shape that [Read an agent](#read-an-agent) describes.

### Forget an agent

`DELETE /v1/agents/{agent}`

Stops the agent and deletes its conversations, their events, its files, its definition and its
triggers. Returns `204`.

```sh
curl -X DELETE $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2 -H "Authorization: Bearer $WARDRIK_TOKEN"
```

### Forget many agents

`DELETE /v1/agents`

Removes each agent in `?agents=`, or every agent the token can access.

| Parameter | Type | Description |
| --- | --- | --- |
| `agents` | string, repeated | agent IDs to forget |

```sh
curl -X DELETE "$WARDRIK_URL/v1/agents?agents=agt_01JF8X5RQ2" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"forgotten": ["agt_01JF8X5RQ2"], "kept": [], "failed": []}
```

Entries in `kept` and `failed` contain `{"id": ..., "why": ...}`. Agents defined by files are
kept. To remove one, delete its file.

### Read an agent's resource use

`GET /v1/agents/{agent}/runtime`

Returns a running agent's memory, message queue length, process count and reductions (a measure
of CPU work). The figures include the current turn and running tool calls. Returns `404` while the
agent is asleep.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/runtime -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"agent": "agt_01JF8X5RQ2", "node": "wardrik@box1", "memory_bytes": 1843200, "binary_bytes": 524288,
 "processes": 3, "message_queue": 0, "reductions": 4810233}
```

### Read what an agent gets

`GET /v1/agents/{agent}/resolved`

Returns what the agent gets from its owner and from `config.yaml`: the user it works for, its
policies, its MCP servers with the tools each one offers, the names of the saved
[computers](/build/computers/) it can use, notify targets, channels and workspaces.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/resolved -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"agent": "agt_01JF8X5RQ2", "principal": {"id": "user_42"},
 "servers": [{"name": "github", "server": "acme:github", "tools": ["github__search_issues", "github__create_issue"]}],
 "capabilities": ["app"],
 "policy": [{"deny": ["shell/*"]}], "policies": {}, "defaults": {"model": "anthropic:claude-haiku-4-5"},
 "notify": [{"name": "ops", "target": "ops"}], "channels": {"slack": "T0123"}, "workspaces": {"agt_runbooks": "read"}}
```

### Move an agent

`POST /v1/agents/{agent}/move`

Restarts the agent on another node. A running turn ends, so send its message again after the move.

| Field | Type | Description |
| --- | --- | --- |
| `node` | string, required | the node's name |

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/move -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"node": "wardrik@box2"}'
```

```json
{"agent": {"id": "agt_01JF8X5RQ2", "status": "idle", "pending": 0, "node": "wardrik@box2"}}
```

## Messages

### Send a message

`POST /v1/agents/{agent}/messages`

Queues a message for the agent. Returns `202`.

| Field | Type | Description |
| --- | --- | --- |
| `content` | string | the text |
| `parts` | array | the text as parts, in place of `content` |
| `call` | object | a tool call for the agent to make itself, in place of `content`: `tool`, the tool's name in policies, and its `arguments` |
| `id` | string | a message ID that you choose; the agent ignores a message with the ID of one of its last 100 |
| `context` | string | what your app knows about what the person is doing, such as the page they are on; the agent reads it after the message, and the conversation and its title show only the message |
| `metadata` | object | data that your app attaches for its own tools, such as the ID of the person's account; the model doesn't read it, and a tool worker gets it with each call in the run that the message starts |

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/messages -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"id": "msg_01", "content": "What is on fire?"}'
```

```json
{"message": {"id": "msg_01", "cursor": "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"}}
```

Read the reply from the [events](#read-events) after `cursor`.

To send a message again safely, for example after a `503` or a lost connection, use the same `id`.
The response has the `cursor` from before the first message, so you can still read its reply. The
TypeScript, Python and Ruby SDKs send a request again by themselves after a `503` with a
`Retry-After` header, up to 2 times, and a message keeps its `id`.

A message with `call` makes one tool call without the agent's model. The agent's policy decides
the call. A call that no rule of the policy allows waits for a person to approve it, even when the
policy's `default` would allow it. The run ends with the tool's result, which the
[events](#read-events) show as `tool_call.completed`, or with `tool_call.denied`:

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/messages -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"id": "msg_02", "call": {"tool": "github/create_issue", "arguments": {"title": "The login page is slow"}}}'
```

### Cancel a turn

`POST /v1/agents/{agent}/cancel`

Ends the current turn and drops queued messages. The agent keeps running. Returns `202`.

```sh
curl -X POST $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/cancel -H "Authorization: Bearer $WARDRIK_TOKEN"
```

### Cancel many agents

`POST /v1/agents/cancel`

Ends the current turn of each agent in `?agents=`, or every agent the token can access. Returns `202`.

```sh
curl -X POST "$WARDRIK_URL/v1/agents/cancel?agents=agt_01JF8X5RQ2" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"cancelled": ["agt_01JF8X5RQ2"]}
```

### List running tool calls

`GET /v1/agents/{agent}/calls`

Lists the agent's running tool calls. Each call names the tool, how long it has run, and the ID of the run it's part of. While the agent is asleep, the list is empty and the agent stays asleep.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/calls -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"calls": [{"id": "toolu_01", "name": "github__search_issues", "elapsed_ms": 1250, "run": "0af7651916cd43dd8448eb211c80319c"}]}
```

### Stop a tool call

`DELETE /v1/agents/{agent}/calls/{call}`

Stops one tool call. The model receives an error and the turn continues. Returns `204`.

```sh
curl -X DELETE $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/calls/toolu_01 -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Approvals

### List waiting calls

`GET /v1/interrupts`

Lists calls pending approval.

| Parameter | Type | Description |
| --- | --- | --- |
| `agents` | string, repeated | agent IDs to cover |

```sh
curl $WARDRIK_URL/v1/interrupts -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"interrupts": [{"agent": {"id": "agt_01JF8X5RQ2", "display_name": "Triage"},
                 "run": "0af7651916cd43dd8448eb211c80319c",
                 "since": "2026-12-19T09:00:00Z",
                 "asked": "Ana",
                 "interrupt": {"id": "toolu_01", "reason": "tool_approval", "message": "Open an issue?", "tool_call_id": "toolu_01"}}]}
```

An entry has `conversation` when the call is in a conversation other than the agent's main one,
and `title`, the conversation's title as [List conversations](#list-conversations) gives it. `run` is the ID of the run that waits, and `since` is when it began to wait. `asked` is who sent the message the run answers: a person's name or ID, or an agent's.

### Approve a call

`POST /v1/agents/{agent}/interrupts/{interrupt}/approve`

Approves one call. The call runs with the model's arguments.

| Field | Type | Description |
| --- | --- | --- |
| `note` | string | text the model receives with the call's result |
| `phrase` | string | the phrase the person typed, for a call whose interrupt is a `tool_challenge` |

If the interrupt's `reason` is `tool_challenge`, the person must type the interrupt's `phrase` to
approve the call. If `phrase` isn't exactly that phrase, the request returns `400` with a message
that gives the phrase, and the call keeps waiting.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/interrupts/toolu_01/approve \
  -H "Authorization: Bearer $WARDRIK_TOKEN" --json '{"note": "Only staging."}'
```

```json
{"decisions": [{"id": "toolu_01", "decision": "approved"}]}
```

### Deny a call

`POST /v1/agents/{agent}/interrupts/{interrupt}/deny`

Denies one call.

| Field | Type | Description |
| --- | --- | --- |
| `reason` | string | text the model receives instead of the call's result |

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/interrupts/toolu_01/deny \
  -H "Authorization: Bearer $WARDRIK_TOKEN" --json '{"reason": "Not this quarter."}'
```

```json
{"decisions": [{"id": "toolu_01", "decision": "rejected"}]}
```

### Decide many calls

`POST /v1/agents/{agent}/decisions`

Approves or denies several pending calls at once.

| Field | Type | Description |
| --- | --- | --- |
| `decisions[].id` | string, required | the waiting call's ID |
| `decisions[].decision` | string, required | `approve` or `reject` |
| `decisions[].note` | string | for an approval, text the model receives with the call's result |
| `decisions[].phrase` | string | for an approval of a `tool_challenge`, the phrase the person typed |
| `decisions[].reason` | string | for a rejection, text the model receives instead of the call's result |

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/decisions -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"decisions": [{"id": "toolu_01", "decision": "reject", "reason": "Not this quarter."},
                         {"id": "toolu_02", "decision": "approve"}]}'
```

```json
{"decisions": [{"id": "toolu_01", "decision": "rejected"}, {"id": "toolu_02", "decision": "approved"}]}
```

### Read a sign-in link

`GET /v1/agents/{agent}/interrupts/{interrupt}/authorization`

Returns the sign-in URL for a call pending with reason `authorization`.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/interrupts/toolu_01/authorization \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"url": "https://github.com/login/device", "code": "WDJB-MJHT"}
```

Only a device sign-in includes `code`.

## Events

### Read events

`GET /v1/events`

Returns agents' [events](/reference/events/) in a JSON page or a server-sent event stream.

| Parameter | Type | Description |
| --- | --- | --- |
| `agents` | string, repeated | required: the agent IDs to read |
| `types` | string, repeated | event types to return, such as `wardrik.run.completed`; all unless set |
| `after` | string | the cursor to read after, such as a page's `next`, a streamed event's `id`, or a `cursor` that another route returns |
| `order` | string | `oldest` (default) or `newest` first |
| `before` | string | with `order=newest`, the cursor to read before, such as a page's `next` |
| `limit` | integer | events per page; 100 unless set |

```sh
curl "$WARDRIK_URL/v1/events?agents=agt_01JF8X5RQ2&types=wardrik.run.completed" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"events": [], "next": "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"}
```

Stream with `Accept: text/event-stream`:

```sh
curl -N "$WARDRIK_URL/v1/events?agents=agt_01JF8X5RQ2" -H "Accept: text/event-stream" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```text
id: W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDJdXQ
data: {"specversion":"1.0","type":"wardrik.run.completed","agent":"agt_01JF8X5RQ2",...}
```

- The SSE `id:` line contains a cursor. It differs from the CloudEvent's `id` inside the JSON.
  To resume a stream, pass the cursor as `Last-Event-ID` or `?after=`.
- Without a cursor, a page starts at the oldest event, and a stream starts at the next new event.
- Deltas have no `id:` line.
- An idle stream sends a comment every 15 seconds.
- If the log was trimmed past your cursor, you receive `wardrik.events.dropped`, whatever `types` you set.

To read the latest events, newest first, and then the page before them:

```sh
curl "$WARDRIK_URL/v1/events?agents=agt_01JF8X5RQ2&order=newest&limit=20" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
curl "$WARDRIK_URL/v1/events?agents=agt_01JF8X5RQ2&order=newest&limit=20&before=$NEXT" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

`GET /v1/agents/{agent}/events` reads one agent's log the same way.

### Read the head cursor

`GET /v1/events/head`

Returns the cursor at the end of the log for the agents in `?agents=`. Pass it as `after` to read only new events.

```sh
curl "$WARDRIK_URL/v1/events/head?agents=agt_01JF8X5RQ2" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"cursor": "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"}
```

### Read a timeline

`GET /v1/agents/{agent}/timeline`

Returns the conversation in readable form, oldest first.

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/timeline -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{
  "items": [
    {"id": "msg_01", "kind": "user", "text": "What is on fire?", "sender": "acme/@ana"},
    {"id": "run_01", "kind": "run", "status": "completed",
     "steps": [{"id": "s1", "type": "text", "text": "Nothing right now.", "live": false}]}
  ],
  "cursor": "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"
}
```

Each step of a run is `thinking`, `text` or `tool`. A `tool` step has `name`, `arguments`, `status` and `result`.

| Parameter | Type | Description |
| --- | --- | --- |
| `limit` | integer | the most items to return, the newest ones. Without it, every item |
| `before` | string | an item ID: return the items before that item, to read older pages |
| `through` | string | an item ID: return that item and the items before it. With `limit=1`, it returns that item alone, such as one run as `run-<ID>`. With `before`, it returns the items that both allow, so the older of the two items decides where the page starts |

```sh
curl "$WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/timeline?through=run-0af7c&limit=1" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

To keep a screen current, read the timeline with `Accept: text/event-stream`. The first event holds
the newest page, with `items` and `more`. Each event after it holds one
change:

- `items`: the items that changed, whole. Show each one in place of the item with the same `id`, or
  after the others if it's new.
- `cleared`: `true` where the conversation was cleared. The items before it are gone.
- `delta`: a piece of text that the model streams. It has `message`, the message's ID, and `text`. The
  run holds the whole text once the step ends.

The events carry no cursor. When the stream drops, open it again for a fresh page.

```sh
curl -N "$WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/timeline?limit=30" \
  -H "Authorization: Bearer $WARDRIK_TOKEN" -H "Accept: text/event-stream"
```

### Read runs

`GET /v1/agents/{agent}/runs`

Returns each turn, newest first, with its cost, and totals across the turns. Each run names its
`conversation`, `null` for the agent's own.

| Parameter | Type | Description |
| --- | --- | --- |
| `all_conversations` | boolean | `true` returns the runs of all the agent's conversations, and the totals across them |
| `trigger` | string | A trigger's name: returns only the runs that the trigger started, and their totals |

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/runs -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{
  "runs": [{"id": "run_01", "status": "completed", "started_at": "2026-10-22T09:00:00Z",
            "finished_at": "2026-10-22T09:00:04Z", "duration_ms": 4120, "model": "anthropic:claude-sonnet-5",
            "tool_calls": 2, "tool_errors": 0, "input_tokens": 1830, "output_tokens": 212, "cost_micro_usd": 8670}],
  "totals": {"runs": 1, "failed": 0, "tool_calls": 2, "input_tokens": 1830, "output_tokens": 212,
             "cost_micro_usd": 8670, "last_at": "2026-10-22T09:00:04Z"},
  "cursor": "W1siYWd0XzAxSkY4WDVSUTIiLG51bGwsNDFdXQ"
}
```

### Replay tool calls with an edited policy

`POST /v1/agents/{agent}/policy_replay`

Runs the agent's recorded tool calls through an edited version of one of its policies, and returns
the calls that the edit would decide differently. Use it to check a policy change before you make
it. No tools run.

| Field | Type | Description |
| --- | --- | --- |
| `name` | string, required | the name of the policy to edit. The agent's definition must name it |
| `policy` | object, required | the edited policy, in the same format as a policy file |
| `limit` | integer | how many of the newest recorded calls to replay, from 1 to 5000. `500` by default |

```sh
curl $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/policy_replay -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"name": "coding", "policy": {"ask": ["shell/*"], "deny": ["secrets/*"]}}'
```

```json
{
  "changed": [{"tool": "shell__exec", "call_id": "call_7", "time": "2026-12-13T12:24:03Z",
               "decision": {"effect": "allow", "cause": "no_rule", "policy": "coding"},
               "replayed": {"effect": "ask", "cause": "rule", "rule": "shell/*",
                            "message": "shell/exec needs your approval.", "policy": "coding"},
               "truncated": false}],
  "unchanged": 41,
  "unanswered": [],
  "skipped": 0
}
```

- `changed` lists each call whose effect would change, newest first. `unchanged` counts the other
  calls.
- Wardrik decides each call with the data it recorded for the call: the arguments, resources and
  annotations, the labels of content the agent had read, and the judge's answers.
- The agent's other policies, such as the deployment's, still apply.
- The judge's model isn't called. If the edit adds or rewords a judge question, the log has no
  answer to it, and the calls that need the answer are listed in `unanswered`.
- Budgets aren't replayed, because they depend on how much was spent at the time.
- `truncated` is `true` when the log shortened the call's arguments. A rule that checks a long text
  argument may then decide differently than it would with the full arguments.
- `skipped` counts calls recorded by an older release, which didn't record the call's arguments.
- Replay reads the agent's main conversation. To replay another conversation, use the conversation
  path.

## Triggers

### Set a trigger

`PUT /v1/agents/{agent}/triggers/{trigger}`

Sets or changes one trigger. Returns `404` if the agent has no definition.

The body has the keys of a [trigger](/reference/agent-files/#triggers): `every`, `at`, `timezone`,
`prompt`, `prompt_file`, `overlap`, `missed`, `jitter`, `max_failures`, `feed`, `webhook`. The
response is the trigger, with `next_at` set to its next run in its time zone, if it has one.

```sh
curl -X PUT $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/triggers/sweep -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"every": "*/30 * * * *", "prompt": "Check the queue.", "overlap": "skip"}'
```

```json
{"name": "sweep", "every": "*/30 * * * *", "prompt": "Check the queue.", "overlap": "skip", "missed": "run_once", "next_at": "2026-11-12T23:30:00Z"}
```

- If `every`, `at` and `timezone` are unchanged, the trigger keeps its next run time.
- An `at` that has passed returns `400`.

### Remove a trigger

`DELETE /v1/agents/{agent}/triggers/{trigger}`

Deletes the trigger. Returns its last state.

```sh
curl -X DELETE $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/triggers/sweep -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"every": "*/30 * * * *", "prompt": "Check the queue.", "overlap": "skip"}
```

### Pause a trigger

`POST /v1/agents/{agent}/triggers/{trigger}/pause`

Stops the trigger from running but keeps it. Returns the trigger with `paused`, which says when
and why it was paused. Pausing a paused trigger changes nothing.

```sh
curl -X POST $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/triggers/sweep/pause -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"name": "sweep", "every": "*/30 * * * *", "prompt": "Check the queue.", "paused": {"at": "2026-12-10T21:00:00Z", "reason": "requested"}}
```

- A paused webhook trigger answers requests with `503`, so the sending service retries later.
- A trigger with `max_failures` pauses itself, with reason `failures`.

### Resume a trigger

`POST /v1/agents/{agent}/triggers/{trigger}/resume`

Starts a paused trigger again. Returns the trigger with `next_at`. The trigger next runs at its
first scheduled time after it resumes, so the runs it missed while paused don't happen. Resuming a
trigger that isn't paused changes nothing.

### Deliver a webhook

`POST /v1/hooks/{agent}/{trigger}`

Sends a webhook request to the agent's webhook trigger. Returns `202`.

- The request needs no token. It authenticates with the trigger's secret, in
  `Authorization: Bearer` or in a Standard Webhooks signature.
- The body can be any content type. Wardrik passes the body and headers to the agent as sent.
- A repeated request sends only one message.
- The route returns `404` if the trigger doesn't exist or the secret doesn't match. It returns
  `503` when the sender should retry later, for example while the trigger is paused.

```sh
curl $WARDRIK_URL/v1/hooks/agt_01JF8X5RQ2/issues \
  -H "Authorization: Bearer s3cret" --json '{"action": "opened"}'
```

`POST /v1/hooks/{agent}/{trigger}/{secret}` takes the secret as the last path segment, for services
that only accept a URL. Treat that URL as a secret.

## Files

These routes read and write the files in an agent's workspace. A role grants reading with the
verb `files`, and writing and deleting with the verbs `file_put` and `file_delete`.

### List files

`GET /v1/agents/{agent}/files`

Returns up to 500 files, newest first, without their content. Set `glob`, such as `skills/**`, to
list only the paths it matches.

```sh
curl "$WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/files?glob=skills/**" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"files": [{"path": "skills/triage/SKILL.md", "version": "3", "bytes": 812, "by": "user_42",
 "at": "2026-11-11T12:00:00Z", "labels": []}]}
```

### Read a file

`GET /v1/agents/{agent}/file?path=PATH`

Returns the file and its content. Returns `404` if there's no file at the path.

```sh
curl "$WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/file?path=MEMORY.md" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"file": {"path": "MEMORY.md", "version": "7", "bytes": 10, "by": "agt_01JF8X5RQ2",
 "at": "2026-11-11T12:00:00Z", "labels": []}, "content": "Likes tea."}
```

### Search memory

`GET /v1/agents/{agent}/memory?query=WORDS`

Returns the agent's files that best answer `query`, best first, each with its best passage. The
search works as the agent's [`search_memory`](/concepts/files-and-memory/#search-memory) tool
does, in the agent's own workspace only. It doesn't search the digests of conversations.

| Parameter | Type | Description |
| --- | --- | --- |
| `query` | string, required | what to find, in plain words |
| `glob` | string | search only the paths that it matches |
| `limit` | integer | the most files to return, from 1 to 20; 5 unless set |

```sh
curl "$WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/memory?query=pumpkin+loaf+launch" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"hits": [{"path": "notes/launches.md", "line": 12, "excerpt": "Posted the pumpkin loaf launch to X at 9:00.",
 "at": "2026-11-11T17:02:00Z", "score": 3.41}]}
```

### Write a file

`PUT /v1/agents/{agent}/file`

| Field | Type | Description |
| --- | --- | --- |
| `path` | string, required | the path in the workspace |
| `content` | string, required | the text, up to 4 MiB |
| `version` | string | write only if the file is at this version; otherwise the write returns `409` |

Without `version`, the write replaces any file at the path. The written file has no labels.
Returns the file without its content.

```sh
curl -X PUT $WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/file -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"path": "MEMORY.md", "content": "Likes tea."}'
```

### Delete a file

`DELETE /v1/agents/{agent}/file?path=PATH`

Returns `204`, or `404` if there's no file at the path.

```sh
curl -X DELETE "$WARDRIK_URL/v1/agents/agt_01JF8X5RQ2/file?path=MEMORY.md" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Channels

### Deliver a chat app's request

`POST /v1/channels/{channel}/{path}`

Routes a chat app's request, such as a Slack event, to the named channel in `config.yaml`.

- The request needs no token. The channel verifies the request's signature.
- The body can be any content type.
- The response carries the channel's status, headers and body, in the chat app's format.
- The route returns `404` if no channel with that name accepts requests.

```sh
curl $WARDRIK_URL/v1/channels/slack/events \
  -H "X-Slack-Signature: v0=a2114d57..." -H "X-Slack-Request-Timestamp: 1531420618" \
  --json '{"type": "url_verification", "challenge": "3eZbrw1aBm2rZgRNFdxV2595E9CY3gmdALWMmHkvFXO7tYXAYM8P"}'
```

```text
3eZbrw1aBm2rZgRNFdxV2595E9CY3gmdALWMmHkvFXO7tYXAYM8P
```

See [Slack](/build/slack/).

## Deployment

### List nodes

`GET /v1/deployment/nodes`

Lists the nodes and how many agents run on each. `running`, `idle` and `parked` count the running
agents by status. `asleep` counts the agents that run on no node.

```sh
curl $WARDRIK_URL/v1/deployment/nodes -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"nodes": [{"name": "wardrik@box1", "agents": 12}, {"name": "wardrik@box2", "agents": 9}],
 "running": 5, "idle": 14, "parked": 2, "asleep": 40}
```

### Read a failure

`GET /v1/deployment/failures/{key}`

Returns a failure that had no plain words, by its key. When the daemon can't describe why
something failed, its message says "It failed for an unknown reason" and gives a key, such as
`fail_k3m9q2x7v4bnq5r`. The daemon keeps the failure in memory for an hour, on the node where it
happened, and a restart forgets it. `reason` is the failure as the code gave it, shortened, with
values that look like secrets removed.

Anyone signed in may read a failure, because only its key reads it, and the key is shown only where
the failure was. If the daemon no longer keeps the failure, the request returns `404`. The
assistant reads failures with its `failures_get` tool.

```sh
curl $WARDRIK_URL/v1/deployment/failures/fail_k3m9q2x7v4bnq5r -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"key": "fail_k3m9q2x7v4bnq5r", "at": "2026-12-25T22:03:23Z",
 "reason": "{{:error, %Anubis.MCP.Error{reason: :send_failure, ...}}, {GenServer, :call, ...}}"}
```

### Read what the deployment is doing

`GET /v1/deployment/activity`

Says whether an agent is working now, and when the deployment next has work due. A host that
suspends the machine while Wardrik is idle reads it to decide when to suspend the machine, and
when to start the machine again.

```sh
curl $WARDRIK_URL/v1/deployment/activity -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"busy": false, "since": "2026-12-14T21:40:12Z", "next_at": "2026-12-15T09:00:00Z"}
```

- `busy` is `true` while an agent answers a message, runs a tool, or has messages queued. An
  agent that waits for a person isn't busy.
- `since` is when what a running agent does last changed, for example when the last answer finished.
  It is `null` when no agent runs.
- `next_at` is the earliest time that work is due: a trigger's next run, or the time when an
  agent stops waiting for a person who hasn't answered. It is `null` when nothing is due. Work
  that is due runs only while Wardrik runs, so a host that suspends the machine starts it again
  before `next_at`.

### Read resource use

`GET /v1/deployment/runtime`

Returns each node's resource use, and the running agents that use the most memory.

| Parameter | Type | Description |
| --- | --- | --- |
| `limit` | integer | how many agents to return; 20 unless set |

```sh
curl $WARDRIK_URL/v1/deployment/runtime -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"nodes": [{"name": "wardrik@box1", "agents": 12, "scheduler_utilization": 0.12, "run_queue": 0,
            "memory": {"total": 98566144, "processes": 31457280, "code": 25165824, "resident": 163577856, "...": "..."},
            "process_groups": [{"module": "WardrikCore.Agent", "application": "wardrik_core", "processes": 12, "memory_bytes": 1572864}],
            "processes": {"count": 1203, "limit": 1048576}, "...": "..."}],
 "agents": [{"agent": "triage", "node": "wardrik@box1", "memory_bytes": 1843200, "processes": 3, "...": "..."}]}
```

- `memory` is in bytes. `resident` is the memory that the operating system reports, on Linux only.
- `process_groups` counts the node's processes by the module that runs them, largest group first.
- `os` holds the machine's load, memory and disks.

### Reload definitions

`POST /v1/deployment/reload`

Rereads every agent's definition, or the definitions of the agents in `?agents=`. Each agent uses its new definition from its next turn.

```sh
curl -X POST $WARDRIK_URL/v1/deployment/reload -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"reloaded": ["wardrik@box1"], "problems": ["agents/broken.md: There's no tool nope here."]}
```

### Read the audit log

`GET /v1/deployment/audit`

Returns a page of the audit log, oldest first, or newest first with `order=newest`.

| Parameter | Type | Description |
| --- | --- | --- |
| `order` | string | `oldest` or `newest` first; `oldest` unless set |
| `starting_after` | integer | oldest first, the sequence number to read after, such as a page's `next` |
| `ending_before` | integer | newest first, the sequence number to read before, such as a page's `next` |
| `limit` | integer | entries per page; 100 unless set |

You can't combine `ending_before` with oldest first, or `starting_after` with newest first, because
each reads in one direction. The request then returns `400`.

```sh
curl "$WARDRIK_URL/v1/deployment/audit?starting_after=11" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"events": [{"specversion": "1.0", "type": "wardrik.agent.defined", "...": "..."}], "next": 12}
```

Each entry is a [CloudEvent](/reference/events/).

### Model prices

A model's price decides what its calls cost, and dollar budgets and ceilings depend on it. Set a
price for a model that the catalog has no price for, such as a coding plan's, or to use a price other
than the catalog's. A price applies to every agent.

These requests need a role that grants `read`, `put` or `delete` on the `deployment` kind.

`GET /v1/deployment/prices`

Lists the prices in `config.yaml`'s [`models`](/reference/config/#models), with `source` set to
`config`, and the prices saved since, with `source` set to `runtime`. `rates` is what calls are
charged, in dollars per million tokens, after `priced_as` and `markup` are applied.

```json
{"prices": [{"model": "zai_coding_plan:glm-5.1", "source": "runtime",
             "price": {"priced_as": "zai:glm-5.1", "markup": 0.5},
             "rates": {"input": 2.1, "output": 6.6, "cache_read": 0.39}}]}
```

`PUT /v1/deployment/prices/{model}`

Sets a model's price, or replaces it. Set either `priced_as`, or both `input` and `output`.

| Field | Type | Description |
| --- | --- | --- |
| `priced_as` | string | another model, whose catalog price is used |
| `input`, `output` | number | dollars per million tokens |
| `cache_read`, `cache_write` | number | dollars per million cached input tokens; the `input` rate unless set |
| `markup` | number | a share added to the price; `0.1` adds 10% |

```sh
curl -X PUT $WARDRIK_URL/v1/deployment/prices/zai_coding_plan%3Aglm-5.1 \
  -H "Authorization: Bearer $WARDRIK_TOKEN" --json '{"priced_as": "zai:glm-5.1"}'
```

- Running agents use the new price from their next turn. Costs already recorded don't change.
- If `config.yaml` prices the model, the request returns `409`. Change the price in the file.

`DELETE /v1/deployment/prices/{model}`

Removes a saved price, and returns it as it was. The model then has the catalog's price, or no price.

## Secrets

These routes manage an owner's secrets, which are encrypted in the vault. The owner is
`deployment`, an org such as `acme`, or a person such as `acme%2F%40jon`, URL-encoded as one path
segment. Owners manage their own secrets. Anyone else needs a
[role](/reference/config/#roles-and-bindings) that grants `read`, `put` or `delete` on the `secret`
kind.

### List secrets

`GET /v1/owners/{owner}/secrets`

Lists the owner's secret names and purposes, never values.

```sh
curl $WARDRIK_URL/v1/owners/acme/secrets -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"secrets": [{"name": "ANTHROPIC_API_KEY", "purpose": "api_key"}, {"name": "linear", "purpose": "grant"}]}
```

`purpose` is `api_key`, `client_secret`, `header`, `signing_secret`, `grant` (a connected account),
`token` (a chat app install) or `secret`.

### Seal a secret

`PUT /v1/owners/{owner}/secrets/{name}`

Stores an encrypted value under the name, replacing any existing one. Returns `204`.

| Field | Type | Description |
| --- | --- | --- |
| `value` | string, required | the secret |
| `purpose` | string, required | `api_key`, `client_secret`, `header` or `signing_secret`; Wardrik reads the secret only for this use |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/secrets/ANTHROPIC_API_KEY -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"value": "sk-ant-0123456789abcdef", "purpose": "api_key"}'
```

`${NAME}` in `config.yaml` resolves the `deployment` owner's secrets.

### Remove a secret

`DELETE /v1/owners/{owner}/secrets/{name}`

Removes the secret. Returns `204`, even if the secret didn't exist.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/secrets/ANTHROPIC_API_KEY -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## OAuth apps

These routes manage the OAuth apps an owner keeps, which people use to connect their accounts. A
sign-in names an app by its owner and name, such as `acme:linear`. People in an org may sign in
with the org's apps, and everyone may sign in with the deployment's apps. Signing in with another
owner's app needs a role that grants `use` on the `provider` kind.

### List OAuth apps

`GET /v1/owners/{owner}/providers`

Lists the owner's OAuth apps, without their client secrets.

```sh
curl $WARDRIK_URL/v1/owners/acme/providers -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"providers": [{"owner": "deployment", "name": "google", "source": "runtime", "issuer": "https://accounts.google.com",
                "client_id": "868288504182-example.apps.googleusercontent.com", "client_secret": {"name": "GOOGLE_CLIENT_SECRET"},
                "scopes": ["https://www.googleapis.com/auth/adwords"], "client_auth": "post", "flow": "browser"}]}
```

### Save an OAuth app

`PUT /v1/owners/{owner}/providers/{name}`

Adds an OAuth app for the owner's users, or replaces the owner's app with that name. The name is
the name of the account that the app connects: up to 32 letters, digits, `-` or `_`. People keep
the accounts they connected with a replaced app.

| Field | Type | Description |
| --- | --- | --- |
| `issuer` | string | the issuer URL, whose metadata names the endpoints |
| `resource` | string | the API that the tokens are for; Wardrik finds the issuer from it when `issuer` isn't set |
| `authorization_endpoint`, `token_endpoint` | string | the endpoints of a service that publishes no metadata |
| `client_id` | string | the app's client ID |
| `client_secret.name` | string | the name of a vault secret stored with purpose `client_secret` |
| `client_auth` | string | `post` (default) or `basic` |
| `scopes` | array | the scopes to request |
| `flow` | string | `browser` (default) or `device` |
| `authorization_params` | object | extra parameters for a browser sign-in, such as `access_type` |

The body requires `issuer`, `resource`, or both endpoints.

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/providers/x -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"authorization_endpoint": "https://x.com/i/oauth2/authorize",
           "token_endpoint": "https://api.x.com/2/oauth2/token", "client_id": "cnh3-example",
           "client_secret": {"name": "X_CLIENT_SECRET"}, "client_auth": "basic",
           "scopes": ["tweet.read", "tweet.write", "offline.access"]}'
```

Returns the stored app, in the format of [List OAuth apps](#list-oauth-apps). If an app in the
configuration has the same name, the request returns `409`.

### Remove an OAuth app

`DELETE /v1/owners/{owner}/providers/{name}`

Removes one of the owner's apps. Returns its last state.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/providers/x -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## MCP servers

These routes manage the MCP servers an owner keeps for its agents. Each server is named
`owner:name`, such as `acme:crm`, and runs on every node. For each server name, an agent gets its
owner's server if there is one, otherwise its org's, otherwise the deployment's. Using another
owner's server needs a role that grants `use` on the `mcp_server` kind.

### List servers

`GET /v1/owners/{owner}/servers`

Lists the MCP servers available to the owner's agents: the owner's, then the org's, then the deployment's.

```sh
curl $WARDRIK_URL/v1/owners/acme/servers -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"servers": [{"owner": "acme", "name": "crm", "source": "runtime", "url": "https://mcp.crm.example/mcp", "auth": "secret",
              "settings": {"url": "https://mcp.crm.example/mcp", "auth": {"secret": {"name": "CRM_KEY"}}}},
             {"owner": "deployment", "name": "github", "source": "config", "url": "https://api.githubcopilot.com/mcp/", "auth": "oauth"}]}
```

`settings` is what a runtime server was saved with, in the fields that
[Save a server](#save-a-server) takes. A server saved before Wardrik kept its settings has only
its `url`, and `auth` where Wardrik can tell it.

### Save a server

`PUT /v1/owners/{owner}/servers/{name}`

Adds an MCP server for the owner's agents, or replaces the owner's server with that name. The
agents can use its tools from their next turn. The name is up to 32 letters, digits, `-` or `_`,
without `__`. Agents list the server's tools as `name/*`.

| Field | Type | Description |
| --- | --- | --- |
| `url` | string, required | the server's `https` Streamable HTTP URL |
| `auth` | object, required | `{"none": {}}`, `{"secret": {"name": ..., "header": ..., "scheme": ...}}`, `{"oauth": {...}}`, or `{"broker": {"credential": ...}}` |
| `only` | array | the tools to include, by name or glob |
| `except` | array | the tools to exclude, by name or glob |
| `trusted` | boolean | `true` marks the server's results as [trusted](/build/mcp/#trust-a-servers-results); default `false`; requires `trust` on `mcp_server` |

`oauth` takes `scopes`, plus either `provider` (an OAuth app's name) or `issuer`, `client_id` and
`client_secret`. When `oauth` is empty, the daemon discovers the server's OAuth metadata.

`broker` takes the name of a credential that the deployment's
[broker](/build/accounts/#a-credential-broker) gives. If no broker gives it, the request returns
`400`. `connected` is always `true`, because the broker decides who must sign in when an agent
calls the server.

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/servers/crm -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"url": "https://mcp.crm.example/mcp", "auth": {"oauth": {}}}'
```

```json
{"server": "crm", "connected": false, "authorization": {"url": "https://auth.crm.example/authorize?client_id=…&state=…"}}
```

- People stay signed in to a replaced server while it signs in the same way. If the server stops
  signing in with its own OAuth app, Wardrik forgets that app and the accounts connected with it.
- If a server in the configuration has the same name, the request returns `409`.
- If you set `trusted` to `true` without permission, the request returns `403` and nothing is saved.

### Remove a server

`DELETE /v1/owners/{owner}/servers/{name}`

Removes one of the owner's servers and deletes its sign-ins.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/servers/crm -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"owner": "acme", "name": "crm", "source": "runtime", "url": "https://mcp.crm.example/mcp", "auth": "secret"}
```

## Connections

These routes manage the caller's connected accounts. Callers see and change only their own
connections. Each OAuth app that the caller may sign in with is listed by its name.

### List connections

`GET /v1/connections`

Lists the available providers, and whether each is connected.

```sh
curl $WARDRIK_URL/v1/connections -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"connections": [{"provider": "github", "connected": true, "signing_in": false},
                 {"provider": "linear", "connected": false, "signing_in": true}]}
```

| Field | Type | Description |
| --- | --- | --- |
| `provider` | string | an OAuth app's name, or the name of an MCP server that has its own sign-in |
| `connected` | boolean | whether the account is connected |
| `signing_in` | boolean | whether a sign-in you started is still under way |

### Connect an account

`POST /v1/connections/{provider}`

Starts a sign-in, or returns `connected: true` if the account is already connected.

```sh
curl -X POST $WARDRIK_URL/v1/connections/github -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"provider": "github", "connected": false, "authorization": {"url": "https://github.com/login/device", "code": "WDJB-MJHT"}}
```

Open `authorization.url`. For a device sign-in, enter `code` there.

### Finish a browser sign-in

`POST /v1/connections/{provider}/pair`

Completes a browser sign-in with the code from its page. Five wrong codes cancel the sign-in.

| Field | Type | Description |
| --- | --- | --- |
| `code` | string, required | the code, such as `BCDF-GHJK` |

```sh
curl $WARDRIK_URL/v1/connections/linear/pair -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"code": "BCDF-GHJK"}'
```

```json
{"provider": "linear", "connected": true, "signing_in": false}
```

### Disconnect an account

`DELETE /v1/connections/{provider}`

Disconnects your account. The next call that needs the account asks you to sign in again. Returns
`204`, or `404` if there is no such connection.

```sh
curl -X DELETE $WARDRIK_URL/v1/connections/github -H "Authorization: Bearer $WARDRIK_TOKEN"
```

### Tell Wardrik about a change from the broker

`POST /v1/broker`

The [credential broker](/build/accounts/#a-credential-broker) sends this when a credential changes.
Returns `202`.

```json
{"type": "granted", "credential": "gmail", "principal": "acme/@maria"}
```

- The request needs no token. The broker signs it with its `secret` in a Standard Webhooks signature.
- On `granted`, the calls waiting for the credential resume.
- On `revoked`, Wardrik deletes the credential's tokens and closes the MCP connections that use them.
- The route returns `404` if the signature doesn't match or the daemon has no broker.

## Notify targets

These routes manage the webhooks and rooms an owner keeps as notify targets for its agents. For each target
name, an agent notifies its owner's target if there is one, otherwise its org's, otherwise the
deployment's. Notifying another owner's target needs a role that grants `use` on the
`notify_target` kind.

### List notify targets

`GET /v1/owners/{owner}/notify_targets`

Lists the notify targets available to the owner's agents: the owner's, then the org's, then the deployment's.

```sh
curl $WARDRIK_URL/v1/owners/acme/notify_targets -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"targets": [{"owner": "acme", "name": "ops", "source": "runtime", "kind": "webhook",
              "url": "https://hooks.acme.example/wardrik", "secret": {"name": "OPS_HOOK_SECRET"}}]}
```

### Save a notify target

`PUT /v1/owners/{owner}/notify_targets/{name}`

Adds a webhook, or a room in one of the deployment's [channels](/reference/config/#channels), as a
notify target, or replaces the owner's target with that name. Agents use the name in `notify`. It is
up to 32 letters, digits, `-` or `_`. If a target in the configuration has the same name, the request
returns `409`.

Give `url` for a webhook, or `channel` and `room` for a room. If the deployment has no channel with
that name, the request returns `400`.

| Field | Type | Description |
| --- | --- | --- |
| `url` | string | an `https` URL; Wardrik doesn't follow redirects |
| `secret.name` | string | the name of a vault secret that signs each notice to a webhook |
| `channel` | string | the name of the channel that the room is in |
| `room` | string | the channel's name for the room, such as `#updates` in Slack or a chat's ID in Telegram |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/notify_targets/ops -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"url": "https://hooks.acme.example/wardrik", "secret": {"name": "OPS_HOOK_SECRET"}}'
```

```json
{"owner": "acme", "name": "ops", "source": "runtime", "kind": "webhook",
 "url": "https://hooks.acme.example/wardrik", "secret": {"name": "OPS_HOOK_SECRET"}}
```

A person's own target replaces their org's target with the same name for that person's agents. For
example, if every agent notifies `ops`, this request sends the notices of Ana's agents to Ana's private
chat in Telegram. Ana's replies there go to the agent that sent the notice. A chat app already shows
the turns of a conversation that takes place in it, so the room gets no notice about those turns.

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme%2F@ana/notify_targets/ops -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"channel": "telegram", "room": "123456789"}'
```

### Remove a notify target

`DELETE /v1/owners/{owner}/notify_targets/{name}`

Removes one of the owner's targets. Returns its last state.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/notify_targets/ops -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Computers

These routes manage the [computers](/build/computers/) that an owner saves for its agents. They need
a role with the verbs `read`, `put` and `delete` on the `computer` kind.

### List computers

`GET /v1/owners/{owner}/computers`

Lists the owner's computers. The deployment's include those in `config.yaml`, with `"source": "config"`.
`agents` lists the agents that name the computer in their `tools`, of those you can read.

```sh
curl $WARDRIK_URL/v1/owners/acme/computers -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"computers": [{"owner": "acme", "name": "app", "source": "runtime", "image": "node:24-bookworm",
                "cpus": 4, "secrets": [{"name": "GH_TOKEN", "credential": "github"}],
                "agents": [{"id": "agt_01JZ8QK5V7M3T9", "name": "builder"}]}]}
```

### Save a computer

`PUT /v1/owners/{owner}/computers/{name}`

Saves a computer, or replaces the owner's computer with that name. Agents use the new version from
their next turn. If a tool in the configuration has the same name, the request returns `409`.

| Field | Type | Description |
| --- | --- | --- |
| `image` | string, required | the container image that a computer starts from, with a tag |
| `setup` | array of strings | shell commands that prepare the computer, in order |
| `directory` | string | the absolute path that commands run in; default `/workspace` |
| `cpus`, `memory_gb` | integer | the computer's size; default `2` and `4` |
| `network` | `"open"` or array of strings | the domains that the computer can reach; default `"open"`, which is every domain |
| `secrets` | array | environment variables for each command. Each has a `name`, and either `key`, the name of the owner's secret sealed for `api_key`, or `credential`, the name of an OAuth app or of a broker's credential |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/computers/app -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"image": "node:24-bookworm", "cpus": 4, "secrets": [{"name": "GH_TOKEN", "credential": "github"}]}'
```

```json
{"owner": "acme", "name": "app", "source": "runtime", "image": "node:24-bookworm", "cpus": 4,
 "secrets": [{"name": "GH_TOKEN", "credential": "github"}], "agents": []}
```

### Prepare a computer

`POST /v1/owners/{owner}/computers/{name}/prepare`

Runs the computer's setup now, so that each computer an agent starts from it starts in seconds.
The request waits while the setup runs, which can take a few minutes. It needs the `put` verb on the
`computer` kind, and it works for the deployment's computers in `config.yaml` too.

- If a setup command fails, the request returns `503` with a message that says which command failed
  and what it printed. Fix the computer's `setup`, save it, and prepare it again.
- If the computer is already prepared, the request returns at once.
- If the setup is already running, the request waits for the same setup. A client that times out can
  send the request again.

```sh
curl -X POST $WARDRIK_URL/v1/owners/acme/computers/app/prepare -H "Authorization: Bearer $WARDRIK_TOKEN"
```

The request returns the computer in the shape that [List computers](#list-computers) shows.

### Remove a computer

`DELETE /v1/owners/{owner}/computers/{name}`

Removes one of the owner's computers. Returns its last state. If an agent names the computer in its
`tools`, the request returns `409`.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/computers/app -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## APIs

These routes manage the [HTTP APIs](/build/apis/) that an owner saves for its agents. They need a
role with the verbs `read`, `put` and `delete` on the `api` kind.

### List APIs

`GET /v1/owners/{owner}/apis`

Lists the owner's APIs. The deployment's include those in `config.yaml`, with `"source": "config"`.
`agents` lists the agents that name the API in their `tools`, of those you can read.

```sh
curl $WARDRIK_URL/v1/owners/acme/apis -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"apis": [{"owner": "acme", "name": "crm", "source": "runtime",
           "openapi": "https://crm.example.com/openapi.json", "base_url": "https://crm.example.com",
           "auth": [{"scheme": "token", "key": "CRM_TOKEN"}],
           "agents": [{"id": "agt_01JZ8QK5V7M3T9", "name": "sales"}]}]}
```

### Save an API

`PUT /v1/owners/{owner}/apis/{name}`

Saves an API, or replaces the owner's API with that name. Wardrik reads the description first, and
returns `400` with the reason if it can't. Agents use the new version from their next turn. If a tool
in the configuration has the same name, the request returns `409`.

| Field | Type | Description |
| --- | --- | --- |
| `openapi` or `discovery` | string, required | the URL of the API's OpenAPI 3 description, in JSON or YAML, or of its Google Discovery document |
| `base_url` | string, required | the URL that calls go to. Wardrik sends secrets only to this URL |
| `auth` | array | where each scheme's token comes from. Each has a `scheme`, and either `key`, the name of the owner's secret sealed for `api_key`, or `credential`, the name of an OAuth app or of a broker's credential |
| `schemes` | array | schemes that the description doesn't name. Each has a `name` and `in`: `bearer`, `header` or `query`. A `header` or `query` scheme also has `parameter`, the header or query parameter that the token goes in |
| `headers` | array | headers that every call sends. Each has a `name`, and one of `value`, `key` or `credential` |
| `argument_headers` | array | headers that each tool takes as optional arguments. Each has a `name` and a `description` |
| `only` | array of strings | the operations to offer, by name or with `*`; default: every operation that Wardrik can sign in to |
| `read_only` | array of strings | operations that change nothing, beyond `GET`s |
| `idempotent` | array of strings | operations that are safe to repeat, beyond `GET`, `PUT` and `DELETE` |
| `timeout` | number | the longest a call may run, in seconds; default `30` |
| `max_result_bytes` | integer | the most bytes of an answer's JSON that the model reads; default `131072` |
| `max_schema_bytes` | integer | the JSON size that each tool's schema is cut to where possible; default `16384` |
| `trusted` | boolean | `true` leaves the `outside` label off the API's results |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/apis/crm -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"openapi": "https://crm.example.com/openapi.json", "base_url": "https://crm.example.com",
           "auth": [{"scheme": "token", "key": "CRM_TOKEN"}], "only": ["contacts_*"]}'
```

```json
{"owner": "acme", "name": "crm", "source": "runtime", "openapi": "https://crm.example.com/openapi.json",
 "base_url": "https://crm.example.com", "auth": [{"scheme": "token", "key": "CRM_TOKEN"}],
 "only": ["contacts_*"], "agents": []}
```

### Remove an API

`DELETE /v1/owners/{owner}/apis/{name}`

Removes one of the owner's APIs. Returns its last state. If an agent names the API in its `tools`,
the request returns `409`.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/apis/crm -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Chat apps

These routes manage the [chat apps](/build/slack/#save-a-slack-app-while-wardrik-runs) that an org
or the deployment saves for its agents. They need a role with the verbs `read`, `put` and `delete`
on the `channel` kind.

### List chat apps

`GET /v1/owners/{owner}/channels`

Lists the owner's chat apps. Those that `config.yaml` gives the owner come first, with
`"source": "config"` and only their name and type. `agents` lists the agents that name the app in
their `channels`, of those you can read.

```sh
curl $WARDRIK_URL/v1/owners/acme/channels -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"channels": [{"owner": "acme", "name": "support", "source": "runtime", "type": "slack",
               "token": "SLACK_BOT_TOKEN", "signing_secret": "SLACK_SIGNING_SECRET",
               "domains": {"acme.com": "acme"},
               "agents": [{"id": "agt_01JZ8QK5V7M3T9", "name": "helpdesk"}]}]}
```

### Save a chat app

`PUT /v1/owners/{owner}/channels/{name}`

Saves a chat app and starts it, or replaces the owner's app with that name and starts it again. The
owner is an org, whose agents the app serves, or `deployment`, for every org's. Seal the app's
secrets for the owner first. A name that `config.yaml` or another owner uses returns `409`.

| Field | Type | Description |
| --- | --- | --- |
| `type` | string, required | the kind of chat app: `slack`, `discord` or `telegram` |
| `token` | string | the name of the owner's secret that holds the bot token, sealed for `api_key`. Without it, the app keeps a token for each workspace it's added to |
| `signing_secret` | string | the name of the owner's secret that holds the app's signing secret, sealed for `signing_secret`. The app then takes Slack's requests at `/v1/channels/{name}/events` and `/v1/channels/{name}/actions` |
| `app_token` | string | the name of the owner's secret that holds an app-level token, sealed for `api_key`, to take Slack's requests over Socket Mode |
| `client_id` | string | the app's client ID, to add one app to many workspaces |
| `client_secret` | string | the name of the owner's secret that holds the app's client secret, sealed for `client_secret` |
| `redirect_uri` | string | where Slack sends someone once they've added the app |
| `domains` | object | the org each email domain's members are users in. An org's app maps only to that org |
| `members` | object | the user each member acts as, by member ID, such as `user:acme/@ana`. An org's app maps only to people in that org |
| `member_groups` | array of strings | the groups that every member mapped to a user is in, for [bindings](/reference/config/#roles-and-bindings) to match. Only the deployment's app can have groups |
| `direct` | string or object | the agent that answers direct messages, or `{"agent": NAME, "per": "member"}` |
| `prompts` | array of strings | the prompts suggested when a member starts a conversation with the app |
| `offering`, `deciding` | string | what a room with no agent, and a member who may not decide, are told |
| `joining` | string | what a member who isn't mapped to a user is told |
| `reasoning` | boolean | whether a thread shows the end of the model's reasoning while the agent works |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/channels/support -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"type": "slack", "token": "SLACK_BOT_TOKEN", "signing_secret": "SLACK_SIGNING_SECRET",
           "domains": {"acme.com": "acme"}}'
```

### Remove a chat app

`DELETE /v1/owners/{owner}/channels/{name}`

Stops and removes one of the owner's chat apps. Returns its last state. If an agent names the app
in its `channels`, the request returns `409`.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/channels/support -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Knowledge

These routes read and write the files an owner shares with agents. See
[Shared knowledge](/concepts/knowledge/). A role grants reading, listing and searching with the verb
`read` on the `knowledge` kind, and writing and deleting with `put` and `delete`.

### List shared files

`GET /v1/owners/{owner}/knowledge`

Returns the owner's files by path, without their content. Set `glob` to list only the paths it
matches.

```json
{"files": [{"path": "refunds.md", "version": "3", "bytes": 812, "by": "user_42",
 "at": "2026-12-16T12:00:00Z", "labels": []}]}
```

### Read a shared file

`GET /v1/owners/{owner}/knowledge/file?path=PATH`

Returns `file` with the fields that the list gives, and its `content`. Returns `404` if there's no file at the path.

### Search shared files

`GET /v1/owners/{owner}/knowledge/search?query=WORDS`

Returns the files that best answer `query`, best first, in the same form as
[Search memory](#search-memory). It takes the same parameters.

### Write a shared file

`PUT /v1/owners/{owner}/knowledge/file`

| Field | Type | Description |
| --- | --- | --- |
| `path` | string, required | the path; agents read `AGENTS.md` before every turn, and search the others |
| `content` | string, required | the text, up to 4 MiB, or 4 KiB for `AGENTS.md` |
| `version` | string | write only if the file is at this version; otherwise the write returns `409` |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/knowledge/file -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"path": "AGENTS.md", "content": "Never email a customer without approval."}'
```

Returns the file without its content.

### Delete a shared file

`DELETE /v1/owners/{owner}/knowledge/file?path=PATH`

Returns `204`, or `404` if there's no file at the path.

## Policies

These routes manage the policies that owners save for their agents. An agent uses a policy when
the agent's definition names it, for example `policy: coding`. Wardrik looks up the name in this
order:

1. The policy that the agent's owner saved under that name.
2. A policy that another owner saved, if the agent's owner may use it. This needs a role that
   grants `use` on the `policy` kind.
3. The deployment's policy.

You can't save a policy with the same name as a policy in the deployment's configuration, such as a
file in `policies/`. Each name refers to one policy.

### List policies

`GET /v1/owners/{owner}/policies`

Lists the owner's policies and their rules. For the owner `deployment`, the list also includes the
policies in the configuration, with `source` set to `config`.

Each policy's `agents` lists the agents that use it. An agent uses a policy when its definition
names the policy and Wardrik picks this owner's policy for that name. The list only includes
agents that your token can read.

```sh
curl $WARDRIK_URL/v1/owners/acme/policies -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"policies": [{"owner": "acme", "name": "coding", "source": "runtime",
               "policy": {"allow": ["web_search"], "ask": ["shell/*"], "deny": ["secrets/*"]},
               "agents": [{"id": "agt_01JF8X5RQ2", "name": "coder"}]}]}
```

### Save a policy

`PUT /v1/owners/{owner}/policies/{name}`

Creates the owner's policy, or replaces the owner's policy with that name. Running agents that use
the policy apply the new version from their next turn. No reload is needed.

| Field | Type | Description |
| --- | --- | --- |
| `policy` | object, required | `allow`, `ask`, `deny`, `default`, `budget` and `judge`, in the shape of a policy file |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/policies/coding -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"policy": {"ask": ["shell/*"], "deny": ["secrets/*"]}}'
```

- If a policy in the configuration has the same name, the request returns `409`. Save the policy
  under a new name, and set that name in the agent's definition.
- If the policy is invalid, the request returns `400` with a message that says what to fix.

### Check a policy

`POST /v1/owners/{owner}/policies/{name}/check`

Checks whether saving the policy would succeed, without saving it. It takes the same fields as
saving a policy. If saving would fail, `problem` says why.

```json
{"valid": false, "problem": "The policy doesn't read: ask takes a list of rules"}
```

### Remove a policy

`DELETE /v1/owners/{owner}/policies/{name}`

Removes one of the owner's policies. Returns the policy as it was before removal.

- If an agent uses the policy, the request returns `409`. Change the agent's definition to name
  another policy first.
- A policy in the configuration can't be removed here. Delete its file and reload the daemon.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/acme/policies/coding -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Workflows

These routes manage the workflows that owners save, and their runs. A workflow has jobs, and a
job can need other jobs. Each job has steps that run a command (`run:`) or ask an agent
(`agent:`). A job can send its work back to an earlier job, and can run once for each combination
of a matrix. See [Run workflows](/build/workflows/).

A run acts for whoever starts it. Its agent steps ask agents as that person, so their roles
decide which agents the run may ask. A job with `runs-on` runs its `run:` steps on that runner,
which also needs `use` on the `runner` kind.

You can't save a workflow with the same name as a workflow in the deployment's configuration.

### List workflows

`GET /v1/owners/{owner}/workflows`

Lists the owner's workflows. For the owner `deployment`, the list also includes the workflows in
the configuration, with `source` set to `config`.

```sh
curl $WARDRIK_URL/v1/owners/acme/workflows -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"workflows": [{"owner": "acme", "name": "fix-issue", "source": "runtime", "saved_by": "acme/@maria",
                "workflow": {"name": "fix-issue", "jobs": {"triage": {"steps": [...]}}}}]}
```

### Read a workflow

`GET /v1/owners/{owner}/workflows/{name}`

Returns one of the owner's workflows, in the same form as each entry of the list.

### Save a workflow

`PUT /v1/owners/{owner}/workflows/{name}`

Creates the owner's workflow, or replaces the owner's workflow with that name. Runs that already
started keep the version that they started with.

| Field | Type | Description |
| --- | --- | --- |
| `workflow` | object, required | `name`, `on`, `env` and `jobs`, in the shape of a workflow file. You can leave out `name`, because the name in the path is used. |

```sh
curl -X PUT $WARDRIK_URL/v1/owners/acme/workflows/fix-issue -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"workflow": {"on": {"workflow_dispatch": {"inputs": {"issue": {"required": true}}}},
           "jobs": {"triage": {"steps": [{"agent": "triager",
                                          "prompt": "Read issue ${{ inputs.issue }}."}]}}}}'
```

- A step's `agent` is the name or the ID of an agent in the owner's org. The deployment's
  workflows use the agents of the deployment's own org. If the org has no agent with that name or
  ID, the run fails at that step.
- If a workflow in the configuration has the same name, the request returns `409`. Save the
  workflow under a new name.
- If the workflow is invalid, the request returns `400` with a message that says what to fix.

### Check a workflow

`POST /v1/owners/{owner}/workflows/{name}/check`

Checks whether saving the workflow would succeed, without saving it. It takes the same fields as
saving a workflow. If saving would fail, `problem` says why.

```json
{"valid": false, "problem": "The workflow doesn't read: jobs.test needs build, which isn't a job"}
```

### Remove a workflow

`DELETE /v1/owners/{owner}/workflows/{name}`

Removes one of the owner's workflows, and returns the workflow as it was before removal. The
workflow's runs are kept, and runs that are still going carry on.

A workflow in the configuration can't be removed here. Remove it from the configuration instead.

### Run a workflow

`POST /v1/owners/{owner}/workflows/{name}/runs`

Starts a run of the workflow, and returns the run as it starts. The run carries on in the
background, and it carries on after a restart.

| Field | Type | Description |
| --- | --- | --- |
| `inputs` | object | The value of each input that the workflow's `on.workflow_dispatch.inputs` declares, by name. An input that you leave out takes its default. |

```sh
curl -X POST $WARDRIK_URL/v1/owners/acme/workflows/fix-issue/runs \
  -H "Authorization: Bearer $WARDRIK_TOKEN" --json '{"inputs": {"issue": "42"}}'
```

```json
{"id": "wfr_01JF8X5RQ2", "owner": "acme", "workflow": "fix-issue", "status": "running",
 "principal": "acme/@maria", "inputs": {"issue": "42"}, "started_at": "2026-12-22T10:00:00Z",
 "finished_at": null, "jobs": [{"id": "triage", "status": "waiting", "attempt": 1, "steps": [], "outputs": {}}]}
```

- If a required input is missing, or an input has the wrong type, the request returns `400`.
- If the caller may not use a runner that a job names, the request returns `403`.

### List a workflow's runs

`GET /v1/owners/{owner}/workflows/{name}/runs`

Lists the workflow's runs, newest first, without their jobs. `limit` sets how many runs to return,
and is 100 unless set.

### Read a run

`GET /v1/owners/{owner}/workflow_runs/{run}`

Returns the run with each job, listed after the jobs that it needs, and each step that has ended. A step's
`log` holds what a `run:` step printed, or an agent step's answer. A job with a matrix lists one
entry for each combination in `instances`, each with its `matrix` values.

Each step has `started_at` and `finished_at`. An agent step has `usage`, the tokens and cost of the
agent's runs. `usage` has `input_tokens`, `output_tokens` and `micro_usd`. Other steps have `null`.

Each job also has its `name`, the IDs of the jobs that it `needs`, and its `send_back`, with `to`
and `max_iterations`, or `null`. When a send-back runs the job again, its `sent_back` holds `from`,
the job that sent the work back, and `iteration`, the number of the job's current run.

To keep a screen current, read the run with `Accept: text/event-stream`. The first event holds the
run as it is. Each event after it holds the whole run again, each time a job or step starts or
ends. The stream stays open after the run ends, because running the run's failed jobs again changes
the same run. When the stream drops, open it again.

```sh
curl -N "$WARDRIK_URL/v1/owners/acme/workflow_runs/wfr_01JF8X5RQ2" \
  -H "Authorization: Bearer $WARDRIK_TOKEN" -H "Accept: text/event-stream"
```

### Read a workflow's stats

`GET /v1/owners/{owner}/workflows/{name}/stats`

Returns how the newest 50 runs of the workflow that have ended went. The answer has `runs`, the
number of runs that it counts, `success`, how many of them succeeded, and `duration_ms`, how long
they took. Each `duration_ms` holds `p50`, the median in milliseconds, and `p95`, the time that 95
in 100 runs stayed within. It is `null` when nothing has ended.

Each entry of `jobs` describes one job of the newest run's workflow:

| Field | Description |
| --- | --- |
| `runs` and `success` | How many times the job ran to success or failure, and how many times it succeeded. |
| `duration_ms` | How long the job took. |
| `sent_back` | In how many runs a send-back ran the job again. |
| `iterations` | The `p50` and `p95` of how many times the job ran in one run, counting its first run. |
| `steps` | Each step of the job, with `runs`, `success`, `duration_ms` and `usage`. |

A step's `usage` adds up the tokens and cost of an agent step's runs in three fields:
`input_tokens`, `output_tokens` and `micro_usd`. It is `null` for a `run:` step. For a job with a
matrix, the steps of every combination count together.

```sh
curl "$WARDRIK_URL/v1/owners/acme/workflows/fix-issue/stats" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

### Deliver a webhook to a workflow

`POST /v1/owners/{owner}/workflows/{name}/hook`

Sends a webhook request to the workflow's `on.webhook`, and starts a run that reads the request's
JSON body as `event`. Returns `202`.

- The request needs no token. It authenticates with the webhook's secret, in the way that its
  `verify` sets.
- A request that the webhook's `when` rejects returns `202` and starts no run.
- A repeated request starts only one run.
- The route returns `404` if the workflow has no webhook or the secret doesn't match.

```sh
curl $WARDRIK_URL/v1/owners/acme/workflows/fix-issue/hook \
  -H "Authorization: Bearer s3cret" --json '{"action": "opened", "issue": 42}'
```

`POST /v1/owners/{owner}/workflows/{name}/hook/{secret}` takes the secret as the last path
segment, for services that only accept a URL. Treat that URL as a secret.

### Cancel a run

`POST /v1/owners/{owner}/workflow_runs/{run}/cancel`

Stops the run's jobs where they are, and returns the run. A run that has already ended stays as
it is.

### Run jobs again

`POST /v1/owners/{owner}/workflow_runs/{run}/rerun`

Runs jobs of a run that has ended again, and returns the run as it starts again. The jobs that
need those jobs run again too. The rest of the run is kept.

| Field | Type | Description |
| --- | --- | --- |
| `jobs` | array of strings | The jobs to run again. Without it, the jobs that failed run again. |

If the run is still going, the request returns `409`.

## Suggestions

These routes manage suggestions: ways to help that agents and people suggest to an owner. A
suggestion has a title, a reason with the evidence, and steps. Each step is an operation and its
input. Every agent can make a suggestion to the person or org that it works for with its tool
`suggest`. A person accepts or declines each suggestion.

- Accepting a suggestion runs its steps in order, acting as the person who accepts it. In a step's
  input, the owner `me` is the suggestion's owner.
- Before any step runs, Wardrik checks that the person may run every step. If the person may not
  run one step, no step runs, and the suggestion stays open.
- If a step fails, the steps after it don't run, and the steps before it stay done. The
  suggestion's `status` is `failed`, and `note` says which step failed and why.
- Declining a suggestion keeps the person's note. No one can make a suggestion with the same name
  again, and an agent that tries gets the note back.
- Each agent, or each person, can have 3 open suggestions for an owner. A suggestion beyond that
  returns `409` until a person accepts or declines one.

Accepting and declining is `decide` on the `suggestion` kind. People decide their own suggestions
without a role. The built-in `workers` and `maintainer` roles can read and make suggestions, but
can't decide them.

### List suggestions

`GET /v1/owners/{owner}/suggestions`

Lists the suggestions made to the owner, newest first. `status` (`open`, `accepted`, `declined` or
`failed`) and `made_by` keep only the suggestions that match.

```sh
curl "$WARDRIK_URL/v1/owners/acme%2F%40jon/suggestions?status=open" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"suggestions": [{"owner": "acme/@jon", "name": "invoice-total", "made_by": "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN",
                  "title": "Total your supplier invoices each week.",
                  "reason": "38 of the 96 emails I sorted this week were supplier invoices.",
                  "steps": [{"operation": "workflows.put", "input": {"owner": "me", "name": "invoice-total", "workflow": {...}}}],
                  "status": "open", "note": null, "made_at": "2026-12-23T18:49:31Z",
                  "decided_at": null, "decided_by": null}]}
```

### Read a suggestion

`GET /v1/owners/{owner}/suggestions/{name}`

Returns one of the owner's suggestions, in the same form as each entry of the list.

### Make a suggestion

`PUT /v1/owners/{owner}/suggestions/{name}`

Makes a suggestion to the owner, or replaces the open suggestion with that name. The caller makes
it, or the agent that acts for the caller.

| Field | Type | Description |
| --- | --- | --- |
| `title` | string, required | The idea in one plain sentence. |
| `reason` | string, required | Why the idea would help, with the evidence. |
| `steps` | array, required | The steps that accepting the suggestion runs, in order. Each step has `operation`, an operation's ID such as `workflows.put` or `agents.create`, and `input`, the operation's input. |

- If a step names an operation that doesn't exist, or its input doesn't match the operation's
  input, the request returns `400`. The message includes the operation's input schema.
- If the suggestion was declined, accepted or failed, the request returns `409`.

### Accept a suggestion

`POST /v1/owners/{owner}/suggestions/{name}/accept`

Accepts an open suggestion and runs its steps. The start of this section describes how. Returns
the suggestion with `status` `accepted`, or `failed` when a step failed. If the caller may not run
a step, the request returns that step's error, such as `403`, and the suggestion stays open. A
suggestion that isn't open returns `409`.

### Decline a suggestion

`POST /v1/owners/{owner}/suggestions/{name}/decline`

Declines an open suggestion. `note`, optional, says why. Agents read the note.

```sh
curl -X POST $WARDRIK_URL/v1/owners/acme%2F%40jon/suggestions/newsletter-digest/decline \
  -H "Authorization: Bearer $WARDRIK_TOKEN" --json '{"note": "I read newsletters myself on Sundays."}'
```

## Agents by name

### Make an agent

`POST /v1/owners/{owner}/agents`

Creates an agent: generates its ID, records its name and owner, and defines it. Returns `201`.

| Field | Type | Description |
| --- | --- | --- |
| `name` | string, required | letters, digits, `_`, `.` or `-`, unique in the org |
| `from` | string | the ID of another agent of the org to make it from |
| any [definition](/reference/agent-files/#keys) key | | the agent's definition |

```sh
curl $WARDRIK_URL/v1/owners/acme%2F%40jon/agents -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"name": "notes", "model": "anthropic:claude-haiku-4-5", "instructions": "You keep Jon'\''s notes."}'
```

```json
{"id": "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN", "name": "notes", "display_name": "notes", "org": "acme", "owner": "acme/@jon"}
```

In the definition, `workspace.shared` names other agents of the org by name. A name that is already in use returns `409`.

With `from`, the new agent gets the other agent's definition, without its `triggers` and `notify`. Any definition keys you send replace the copied ones. Whenever the other agent is defined again, by a reload or through the API, Wardrik defines the copy again too. The copy keeps its own `triggers` and `notify`. This is how each person gets their own copy of a shared assistant:

```sh
curl $WARDRIK_URL/v1/owners/acme%2F%40jon/agents -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"name": "assistant.jon", "from": "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN"}'
```

The copy belongs to `acme/@jon`. It works for Jon, also on a schedule, and the agents it makes with `agent_create` are Jon's too.

### Find agents

`GET /v1/owners/{owner}/agents`

Lists the agents in the owner's org that the token can read.

| Parameter | Type | Description |
| --- | --- | --- |
| `name` | string | the agent's name; without it, every agent is listed |

```sh
curl "$WARDRIK_URL/v1/owners/acme/agents?name=notes" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"agents": [{"id": "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN", "name": "notes", "display_name": "notes", "org": "acme", "owner": "acme/@jon"}]}
```

## Ceilings

### List ceilings

`GET /v1/owners/{owner}/ceilings`

Lists the org's spending ceilings, with what was spent and the approved extensions in the current
period.

```sh
curl $WARDRIK_URL/v1/owners/acme/ceilings -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"ceilings": [{"ceiling": "plan", "per": "month", "on_exhausted": "ask", "limit": {"usd": 20.0},
               "spent": {"usd": 12.4, "tokens": 81200}, "granted": {}, "starts_over": "2026-11-01"}]}
```

## Packs

A pack is a folder of text files. It describes agents, their policies, their files, workflows,
and what they need. The format is described in [wardrik-dev/packs](https://github.com/wardrik-dev/packs/blob/main/FORMAT.md).

The preview request and the install request take the same body:

| Field | Type | Description |
| --- | --- | --- |
| `files` | object | Required. The text of each file in the pack, by the file's path in the pack. |
| `answers` | object | The answer to each of the pack's inputs, by the input's name. The `timezone` input is `Etc/UTC` unless you give it. The `org` input is the owner's org. |
| `secrets` | object | The value of each secret that the pack asks for, by the secret's name. |
| `accounts` | object | The MCP servers that each of the pack's accounts uses, by the account's name. For example, `{"mail": ["mail_work"]}` makes an agent's `mail/*` tools into `mail_work/*` tools. Each server must be one that the owner's agents can use: one of the owner's servers, a server that another owner lets them use, such as one of the deployment's, or a server that `config.yaml` declares. |
| `as` | string | The name for the agent of a pack that has one agent. A policy or notify target that has the agent's name gets the new name too. Any other policy or notify target gets the new name, a `-`, and its own name. |
| `prefix` | string | Text to put before the name of every agent, policy, notify target and workflow. For example, `mine-`. Give `as` or `prefix`, not both. |

When you give `as` or `prefix`, the pack's references to its own agents, policies, notify targets
and workflows change to match. These references change: each agent's `policy` and `notify`, each
agent's workspace mounts, the pack's `first_ask`, the `agent:NAME` entries in `local`, and each
workflow's `name` and the `agent` of its steps.

Installing saves each workflow in the pack's `workflows/` folder with `workflows.put`, after the
agents. When a workflow doesn't read once every input has a value, installing stops before it
saves anything.

A pack's account may list two settings under `server`: `gated` and `except`. Installing the pack
adds the account's names to the same settings of each server that the account uses:

- `gated` lists the tools that wait for a person's approval. A server without a `gated` setting
  already holds back each tool that isn't marked read-only, so installing doesn't change it. A
  server whose `gated` is `true` already holds back every tool, so installing doesn't change it
  either.
- `except` lists the tools that the agent doesn't see.

Installing never changes any other setting of a server that the owner already has. For example,
it never changes `only` or `trusted`. Both requests refuse a pack whose account lists any other
setting under `server`.

Installing doesn't change another owner's server, because that owner's agents use it too, and a
request can't change a server that `config.yaml` declares. When such a server lacks the account's
names, Wardrik adds them to the policy of each of the pack's agents that uses the server instead.
The policy refuses each `except` tool and asks a person before each `gated` tool runs. The agent
still sees those tools. When the agent has no policy from the pack, Wardrik lists the server
under `missing`, with the names to add.

### Preview a pack

`POST /v1/owners/{owner}/packs/preview`

Shows what installing the pack would do, and saves nothing. The answer lists these things:

- the agents, with their tools, triggers and policy;
- each workflow's name and the definition that the pack holds;
- each policy's rules and budget;
- what the pack needs;
- what installing would save;
- what the owner already has under the same name;
- what the request is still missing;
- which agent, policy and workflow names the owner's org already uses.

`missing` lists what installing still needs, by kind:

- `inputs`, `secrets` and `accounts` list what the request doesn't give.
- `servers` lists each server that an account uses and that doesn't exist. It also lists each
  server that `config.yaml` declares and that lacks some of the account's names. An operation
  can't change `config.yaml`, so the entry shows the names to add to the server. For example,
  `search (config.yaml's mcp.search needs except: ADMIN_*)` means that you add `ADMIN_*` to the
  `except` list of `mcp.search` in `config.yaml`.
- `credentials` lists each credential that one of the pack's computers or APIs gives to commands
  or requests, when the owner has no OAuth app with that name and the deployment's broker doesn't
  answer it. For example, `github` means that you connect an OAuth app named `github` first. A
  computer or API that the owner already has is kept, so its credentials aren't checked.
- `channels` lists each channel that an agent's `notify` posts to when no workspace in that channel
  is connected for the owner or the owner's org. For example, `slack` for an agent that notifies
  `slack:#eng` means that you add the Slack app to a workspace first.
- `local` lists each of the pack's `local` settings that the daemon's `config.yaml` doesn't hold,
  by its path in `config.yaml`. For example, `harnesses.claude` or `roles.ops-observer`.

```sh
curl $WARDRIK_URL/v1/owners/acme/packs/preview -H "Authorization: Bearer $WARDRIK_TOKEN" \
  -H 'content-type: application/json' \
  -d '{"files": {"pack.yaml": "name: release-watch\nversion: 0.2.0\n...", "agents/release-watch.md": "..."},
       "answers": {"work": "A Phoenix app"}}'
```

```json
{"name": "release-watch", "version": "0.2.0",
 "agents": [{"name": "release-watch", "tools": ["self/*", "files"], "policy": "release-watch",
             "triggers": [{"name": "open-items", "every": "0 8 * * 1", "timezone": "Etc/UTC"}]}],
 "saves": [{"operation": "policies.put", "name": "release-watch"}], "kept": [],
 "missing": {"inputs": [], "secrets": [], "accounts": [], "servers": [], "credentials": [],
             "channels": [], "local": []},
 "workflows": [], "taken": {"agents": [], "policies": [], "workflows": []}}
```

### Install a pack

`POST /v1/owners/{owner}/packs`

Installs the pack for the owner. Wardrik saves each part with its own request, acting as the caller.
The caller needs the same permissions that saving each part by hand needs. Wardrik saves the
parts in this order:

1. secrets, MCP servers, APIs, computers and notify targets;
2. the accounts' `gated` and `except` names, on the owner's servers that lack them;
3. policies, with the names that another owner's servers lack;
4. each agent with its triggers, and then the agent's files.

Then Wardrik sends the pack's `first_ask`.

- When the owner already has a secret, server, API, computer or notify target with the same name,
  Wardrik keeps the owner's one as it is. The answer lists it under `kept`.
- When anything is listed under `missing`, or when an agent name or policy name is already taken,
  Wardrik saves nothing.
- When the owner already has a policy with the same name and the same rules, Wardrik keeps it and
  lists it under `kept`. So you can run an install again after it stopped partway, once you fix
  what stopped it. An agent that the first install made still takes its name, so give `prefix`
  or remove the agent first.
- The pack's `local` settings must already be in the daemon's `config.yaml`. The
  `wardrik pack install` command adds them and restarts the daemon before it installs the pack.
  Wardrik Cloud can't hold `local` settings.
- When a request fails partway, installing stops. The parts that Wardrik saved before the failure
  stay saved, and the error lists them.

```json
{"agents": [{"name": "release-watch", "id": "agt_01..."}],
 "saved": [{"operation": "policies.put", "name": "release-watch"},
           {"operation": "agents.create", "name": "release-watch"},
           {"operation": "agent.file_put", "name": "release-watch/WATCHING.md"},
           {"operation": "agent.ask", "name": "release-watch"}],
 "kept": []}
```

## Settings

The [settings](/run/dashboard/#change-settings) that can change while the daemon runs, with the keys
of [`config.yaml`](/reference/config/). A caller needs a role on the deployment.

### Read the settings

`GET /v1/config`

```sh
curl $WARDRIK_URL/v1/config -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"saved": {"agents": {"max_per_node": 200}}, "config": {"defaults": {"model": "openai:gpt-5"}},
 "schema": {"type": "object", "properties": {}}}
```

- `saved` holds the saved settings. `config` holds those `config.yaml` sets, which win. It leaves out
  the keys in `media`.
- `problem` is there when Wardrik can't use the saved settings, and says why.
- `schema` is a JSON Schema of the settings that you can save. The example leaves out its properties.

### Save the settings

`PUT /v1/config`

Replaces the saved settings, so send every setting you want to keep. Returns the settings in
the shape of `GET /v1/config`.

| Field | Settings |
| --- | --- |
| `agents` | `max`, `max_per_node`, `max_memory`, `max_cpu`, `hibernate_after` |
| `idle_timeout`, `approval_timeout`, `retention` | a number, or `"infinity"` |
| `defaults` | `model` |
| `models.options` | `temperature`, `max_tokens`, `reasoning_effort` |
| `models.gateway` | every [gateway setting](/run/model-gateway/#settings) |
| `models.endpoints` | [endpoints](/reference/config/#models) by name |
| `sprites` | `prefix`, `base_url` |
| `media` | a bucket or a service, with the fields of [`media`](/reference/config/#media) but without its keys, which you seal as secrets |

```sh
curl -X PUT $WARDRIK_URL/v1/config -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"agents": {"max_per_node": 200}, "models": {"gateway": {"max_per_provider": 128}}}'
```

If only settings under `models` changed, every node applies them while it runs. If another setting
changed, Wardrik restarts on every node, which takes a few seconds. Settings that don't
work return `400` with the reason, and nothing changes.

## Health

### Check that Wardrik runs

`GET /health` returns `200` while the daemon runs. `GET /ready` returns `200` once the daemon has
started its agents and reaches its store, and `503` until then. Neither takes a token. Use them for a container's
or a load balancer's checks.

```sh
curl $WARDRIK_URL/ready
```

```json
{"status": "ready"}
```

### Check the deployment

`GET /v1/health`

Runs the checks that [`wardrik doctor`](/reference/cli/) runs, and lists the secrets that the
deployment needs and doesn't have. It can take a few seconds, because it calls the services that the
deployment uses. A caller needs a role on the deployment.

```sh
curl $WARDRIK_URL/v1/health -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"checks": [{"status": "ok", "name": "storage", "found": "keeps everything on this node's disk"}],
 "missing": [{"name": "BRAVE_API_KEY", "purpose": "api_key", "uses": ["agent finder's web_search"],
              "ask": "A Brave Search API key, for web_search.", "restart": false}]}
```

- `status` is `ok`, `warn` or `fail`.
- [Save](#secrets) a missing secret under its `name`, with its `purpose`. `link` says where to get one.
- `restart` is `true` when Wardrik uses the secret only after a restart.

## Dump the store

`GET /v1/dump`

Streams everything that the store holds. Each line is a JSON object. Only the admin can call it.
`wardrik dump` uses it, and [`wardrik restore`](/run/upgrade-and-back-up/#back-up) reads the result.
The last line is `{"end": true}`. If that line is missing, the dump isn't whole.

```sh
curl $WARDRIK_URL/v1/dump -H "Authorization: Bearer $WARDRIK_TOKEN" -o wardrik.dump
```

## Personal data

You can export or erase everything the deployment holds about one person. The person can do it
themselves, and so can an app token acting for them with `Wardrik-User`. Only an `admin` binding
covers another person's data. The owner must be a person, such as `acme%2F%40ana`, or `me`. If the
owner is an org or `deployment`, the request returns `400`. MCP clients and agents get no tool for
these routes.

### Export a person's data

`GET /v1/owners/{owner}/data`

Streams what the deployment holds about the person. Each line is a JSON object. The first line names
the person and the time of the export, and the last line is `{"end": true}`. If that line is
missing, the export isn't whole. Each line between has a `type`:

| `type` | What the line holds |
| --- | --- |
| `token` | the name and expiry of an API token that acts as the person, never its secret |
| `agent` | one of the person's agents, with its definition |
| `conversation` | a conversation, with its timeline and its `digest`: the person's agents' conversations and the person's private conversations on other agents |
| `file` | a file of one of the person's agents |
| `knowledge` | one of the person's shared knowledge files |
| `secret` | the name and kind of a secret or connection, never its value |
| `owned` | the kind and name of a setting the person saved, such as an MCP server |
| `suggestion` | a suggestion that an agent made for the person |
| `run` | a workflow run that the person started or owns |
| `installation` | a chat installation that the person added |
| `shared_conversation` | a reference to a shared conversation that the person started on another agent |
| `audit` | an audit entry where the person acted, or where an app acted for them |

```sh
curl $WARDRIK_URL/v1/owners/me/data -H "Authorization: Bearer $WARDRIK_TOKEN" \
  -H "Wardrik-User: cust_42" -o cust_42.ndjson
```

```json
{"wardrik_personal_data": 1, "person": "shop-customers/@cust_42", "exported_at": "2026-12-27T09:00:00Z"}
{"type": "secret", "name": "SHOP_KEY", "kind": "secret"}
{"end": true}
```

### Erase a person's data

`DELETE /v1/owners/{owner}/data`

Deletes what the deployment holds about the person, in this order:

1. It revokes the person's tokens.
2. It forgets the person's agents, with their conversations, files and events.
3. It forgets the person's private conversations on other agents.
4. It deletes the person's secrets and connections.
5. It removes the settings the person saved.
6. It deletes the person's suggestions, knowledge files, chat installations and workflow runs.
7. It writes `wardrik.person.erased` to the audit, with how many of each it removed.

The answer says how many of each it removed, and what it kept and why. It keeps an agent that a
file in `agents/` declares, because the file defines the agent again on the next reload. It keeps
the shared conversations that the person started, because other people read them. Erasing again
removes nothing more, so every count is `0` once nothing of the person is left.

```sh
curl -X DELETE $WARDRIK_URL/v1/owners/me/data -H "Authorization: Bearer $WARDRIK_TOKEN" \
  -H "Wardrik-User: cust_42"
```

```json
{"person": "shop-customers/@cust_42",
 "removed": {"agents": 1, "conversations": 2, "secrets": 1, "owned": 0, "suggestions": 0,
             "knowledge": 3, "runs": 0, "installations": 0, "tokens": 0, "shared": 0},
 "kept": []}
```

## Password

`PUT /v1/password`

Sets the admin's password. The last one stops working at once. Only the admin can call it. Returns
`204`.

```sh
curl -X PUT $WARDRIK_URL/v1/password -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"password": "a long random password"}'
```

## Tokens

### List tokens

`GET /v1/tokens`

Lists every token, without its secret.

```sh
curl $WARDRIK_URL/v1/tokens -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"tokens": [{"id": "mzxw6ytboi", "name": "ana's laptop", "subject": "user:acme/@ana",
             "groups": ["payments-eng"], "expires": "2026-12-01T00:00:00Z"}]}
```

### Create a token

`POST /v1/tokens`

Creates a token that authenticates as `subject`. Returns `201` with the secret, shown once.

| Field | Type | Description |
| --- | --- | --- |
| `name` | string, required | what the token is for |
| `subject` | string, required | a person, such as `user:acme/@ana`, or `agent:ID` for an agent's own token |
| `groups` | array | the user's groups, which [bindings](/reference/config/#roles-and-bindings) can name |
| `expires_in` | integer | the lifetime in seconds, from 60 to a year; 30 days unless set |

```sh
curl $WARDRIK_URL/v1/tokens -H "Authorization: Bearer $WARDRIK_TOKEN" \
  --json '{"name": "ana laptop", "subject": "user:acme/@ana", "groups": ["payments-eng"], "expires_in": 2592000}'
```

```json
{"id": "mzxw6ytboi", "name": "ana laptop", "subject": "user:acme/@ana", "groups": ["payments-eng"],
 "expires": "2026-12-01T00:00:00Z", "secret": "wdk_mzxw6ytboi_0123456789abcdef"}
```

Only the `admin` user can create a `user:admin` token.

### Create a sign-in link

`POST /v1/tokens/web`

Returns a link that signs the caller in to the [dashboard](/run/dashboard/) and opens its chat page.
With `{"agent": ID}` in the body, the link opens the chat with that agent. The link works once,
within two minutes. Signing in creates a token for the caller that lasts `web.session_days`. Only
user tokens can sign in. Returns `404` while `web.enabled` is `false`.

```sh
curl -X POST $WARDRIK_URL/v1/tokens/web -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"url": "http://127.0.0.1:4747/web/sign-in?code=..."}
```

### Revoke a token

`DELETE /v1/tokens/{id}`

Revokes the token immediately. Returns `204`.

```sh
curl -X DELETE $WARDRIK_URL/v1/tokens/mzxw6ytboi -H "Authorization: Bearer $WARDRIK_TOKEN"
```

## Documentation

Any token can search and read Wardrik's documentation. The daemon reads it from
docs.wardrik.tech, which describes the latest release, and keeps it for an hour.

### Search the documentation

`GET /v1/docs?query=QUERY`

Returns the five pages that best match the query, best first. Returns `503` if the documentation
can't be loaded and the daemon has no copy of it.

```sh
curl "$WARDRIK_URL/v1/docs?query=triggers" -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"pages": [{"title": "Triggers", "url": "https://docs.wardrik.tech/build/triggers/",
            "description": "Start an agent on a clock, a feed or a webhook."}]}
```

### Read a page

`GET /v1/docs/page?url=URL`

Returns the Markdown of the page at a URL that a search returned. Returns `404` for any other URL.

```sh
curl "$WARDRIK_URL/v1/docs/page?url=https://docs.wardrik.tech/build/triggers/" \
  -H "Authorization: Bearer $WARDRIK_TOKEN"
```

```json
{"title": "Triggers", "url": "https://docs.wardrik.tech/build/triggers/", "markdown": "..."}
```

## Tool workers

`GET /v1/workers` accepts outbound WebSocket connections from tool workers. See [Tools in your app](/build/tool-workers/).

- Messages follow MCP `2025-06-18`. Each message is JSON-RPC 2.0, one per text frame.
- Wardrik is the client. It sends `initialize`, `tools/list`, `tools/call` and `notifications/cancelled`.
- A call's `_meta` has the calling `agent` and an `idempotencyKey`. Return `_meta.costUsd` to report cost.
- A call's `_meta.principal` names the person the call acts for. A worker that connects with an
  app token gets the person's ID in your app, such as `cust_42`. A worker that connects with a `user:`
  token gets the whole ID, such as `acme/@ana`.
- A worker that connects with an [app token](/run/orgs/#app-tokens-act-for-your-own-users) and no
  `Wardrik-User` header serves the agents of every person in the token's org, with no binding.
  This route is the only one that takes an app token without `Wardrik-User`. A worker that
  connects with a `user:` token serves the agents that a binding lets it `serve`.
- A tool annotated `openWorldHint: true` in `tools/list` returns [untrusted content](/concepts/outside-content/)
  in every result. To label one result, return `_meta.labels`, such as `["outside"]`.
- Agents with `workers/*` in `tools` see each worker tool as `workers__NAME`.
- A request with a valid token that isn't a WebSocket upgrade returns `426`. The socket closes with
  `1008` when the token is revoked or expires.
