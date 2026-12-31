# Changelog

## Unreleased

## 0.1.13 (2026-12-30)

- The description of an agent definition's `digest` says which conversations find a digest.

## 0.1.12 (2026-12-29)

- No changes to the SDK. This version is released together with wardrik_protocol 0.1.30.

## 0.1.11 (2026-12-29)

- Saving a notify target takes a `channel` and a `room` in place of a `url`, to notify a room in a chat app.

## 0.1.10 (2026-12-29)

- No changes to the SDK. This version is released together with wardrik_protocol 0.1.28.

## 0.1.9 (2026-12-29)

- A chat app that a client saves with `channels.put` can have `member_groups`, the groups that its members are in.

## 0.1.8 (2026-12-28)

- A chat app that a client saves with `channels.put` can have the type `telegram`.

## 0.1.7 (2026-12-28)

- The settings that `config.save` takes have `services`, the HTTP services that answer tools for every agent.

## 0.1.6 (2026-12-28)

- `WorkflowEntry` has `jobs`, and a workflow run's job has `if`.
- A field that the protocol allows to be `null`, such as a job's `send_back`, is typed `… | None`.
- `WorkflowRun` has `title`.
- `WorkflowSecrets`, what `workflows.secrets` answers.
- `ConfigInput`'s `agents` has `max`, the most agents the deployment can define.

## 0.1.5 (2026-12-28)

- `Wardrik.policy` and `AsyncWardrik.policy` serve the decorated function as an app policy: it
  decides how a person is asked about a call that your app doesn't run, such as a call to an MCP
  server's tool. It sets the message, makes the person type a phrase, or refuses the call. Agents
  never get a policy as a tool.
- `ToolContext.confirm` takes `phrase`, which the person must type to approve the call.
  `ConfirmOutcome.phrase` holds it.
- `ToolContext.name` is the call's name, which in an app policy is the name of the call that the
  policy decides.
- An interrupt's `reason` can be `tool_challenge`. Such an interrupt has `phrase`, the phrase that
  the person types to approve the call, and an approval passes it as `phrase`.
- `Wardrik.stop(timeout=25)` and `AsyncWardrik.stop(timeout=25)` stop `work` without losing calls.
  The worker lists no tools, so the server sends new calls to other workers, waits up to `timeout`
  seconds for the calls that are running, then disconnects.
- A worker waits a random time before it connects again, up to a delay that starts at 0.5 seconds
  and doubles to at most 10 seconds, so that workers that lost a server node together don't all
  connect again at once. Before, every worker waited the same delay, of up to 30 seconds.
  Each attempt waits up to 3 seconds for a connection, not 10, so an attempt that reaches a node
  that has gone fails sooner.
- Breaking: `agent.timeline()`, `agent.stream_timeline()` and `load_ui_messages(agent)` read the
  newest 20 items of a conversation, not the whole conversation. Pass `limit` for another page
  size. `more` says whether older items exist, and `before`, the ID of a page's first item, reads
  the page before it. `agent.each_timeline_page()` yields every page, newest first, to read the
  whole conversation. `load_ui_messages(agent, before=...)` loads older messages.
- The reference for `through` on `timeline` says that a read with both `before` and `through`
  returns the items that both allow.
- `wardrik.handler()` returns an ASGI app that answers calls to the same tools as `work()`, one
  signed HTTP request at a time, so your app keeps no socket open. A function that isn't `async`
  runs in a thread. It checks each request's Standard Webhooks signature with `secret`, which
  defaults to `WARDRIK_WORKER_SECRET` and takes a list while you rotate it. The deployment lists
  your app's URL under `workers:` in `config.yaml`.
- The reference for `calls` says that it returns an empty list while the agent is asleep, with
  wardrik_daemon 0.1.43 or later.
- A request that the server answers with `503` and a `Retry-After` header, as when an agent is busy
  starting, is sent again after that many seconds, up to 2 times. `max_retries` in `Wardrik()` and
  `AsyncWardrik()` changes how many times, and `0` turns it off.

## 0.1.4 (2026-12-27)

- `ToolContext.user` is the person's ID as your app names it, as `cust_42`, when the
  worker runs with an app token and the server is wardrik_daemon 0.1.42 or later. A worker that
  runs with a `user:` token gets the whole ID, as `acme/@ana`.
- `wardrik.as_user(id).export_data()` yields everything the deployment holds about a person, one
  line at a time, and `erase_data()` deletes it. `person.export` and `person.erase` are the
  operations underneath.
  They need wardrik_daemon 0.1.42 or later.

## 0.1.3 (2026-12-27)

- `tool` takes `open_world=True` when every result holds content from strangers, such as web pages,
  and `context.label("outside")` labels a single result. After such a result, the agent's gated calls
  need a person's approval, unless the policy lists them under `allow_after`. Each outcome from
  `call_tool` has the call's `labels`.
- `ToolContext` can `deny` a call, or `confirm` it with a person first, and `tool` takes `before`
  functions for those rules. The context also has the call's `id`, `conversation`, `user`, `metadata` and
  `confirmed`. `wardrik.testing.call_tool` calls a tool in a test.
- A message to ask takes `metadata`, data that your app attaches for its own tools. The model doesn't
  read it, and a tool worker gets it with each call in the run.
- A decision's `cause` can be `tool`: the tool itself asked a person to confirm the call.

## 0.1.2 (2026-12-27)

- The event type `wardrik.interrupt.decided`, which the audit log has for each approval and denial.

## 0.1.1 (2026-12-26)

- `wardrik.ai` connects an agent to the `useChat` hook of the AI SDK. `stream_ui_messages` answers the
  hook's requests, with tool approvals in the chat, and `load_ui_messages` loads a conversation's
  history. Both work with the async and the blocking client. See
  [Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/).

## 0.1.0 (2026-12-26)

- The first release: `Wardrik` and `AsyncWardrik`, a typed method for every operation of the HTTP
  API, streams that reconnect, and tools that agents call in your app.
