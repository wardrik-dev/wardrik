# Changelog

## Unreleased

## 0.1.41 (2026-12-30)

- The description of an agent definition's `digest` says which conversations find a digest.

## 0.1.40 (2026-12-29)

- No changes to the SDK. This version is released together with wardrik_protocol 0.1.30.

## 0.1.39 (2026-12-29)

- Saving a notify target takes a `channel` and a `room` in place of a `url`, to notify a room in a chat app.

## 0.1.38 (2026-12-29)

- The comments in the types describe the client and its events in plainer sentences.

## 0.1.37 (2026-12-29)

- A chat app that a client saves with `channels.put` can have `member_groups`, the groups that its members are in.

## 0.1.36 (2026-12-28)

- A chat app that a client saves with `channels.put` can have the type `telegram`.

## 0.1.35 (2026-12-28)

- The settings that `config.save` takes have `services`, the HTTP services that answer tools for every agent.

## 0.1.34 (2026-12-28)

- `WorkflowEntry` has `jobs`, and a workflow run's job has `if`.
- `WorkflowRun` has `title`.
- `WorkflowSecrets`, what `workflows.secrets` answers.
- `ConfigInput`'s `agents` has `max`, the most agents the deployment can define.

## 0.1.33 (2026-12-28)

- `wardrik.policy({ name, patterns, input, execute })` serves an app policy: it decides how a
  person is asked about a call that your app doesn't run, such as a call to an MCP server's tool.
  It sets the message, makes the person type a phrase, or refuses the call. Agents never get a
  policy as a tool.
- `context.confirm(message, { phrase })` asks the person to type `phrase` to approve the call. A
  `confirm` outcome holds it as `phrase`.
- `context.name` is the call's name, which in an app policy is the name of the call that the policy
  decides.
- An interrupt's `reason` can be `tool_challenge`. Such an interrupt has `phrase`, the phrase that
  the person types to approve the call, and an approval passes it as `phrase`.
- `wardrik.stop({ timeout })` stops `work` without losing calls. The worker lists no tools, so the
  server sends new calls to other workers, waits up to `timeout` milliseconds for the calls that are
  running, then closes the socket. `timeout` defaults to `25_000`.
- A worker waits a random time before it connects again, up to a delay that starts at 500
  milliseconds and doubles to at most 10 seconds, so that workers that lost a server node together
  don't all connect again at once. Before, every worker waited the same delay, of up to 30 seconds.
  Each attempt waits up to 3 seconds for a connection, where before it waited as long as the
  system allowed, so an attempt that reaches a node that has gone fails sooner.
- Breaking: `agent.timeline()`, `agent.streamTimeline()` and `loadUIMessages(agent)` read the
  newest 20 items of a conversation, not the whole conversation. Pass `limit` for another page
  size. `more` says whether older items exist, and `before`, the ID of a page's first item, reads
  the page before it. `agent.eachTimelinePage()` yields every page, newest first, to read the
  whole conversation. `loadUIMessages(agent, { before })` loads older messages.
- The reference for `through` on `timeline` says that a read with both `before` and `through`
  returns the items that both allow.
- `wardrik.handler()` returns a fetch handler, `(request: Request) => Promise<Response>`, that
  answers calls to the same tools as `work()`, one signed HTTP request at a time, so your app keeps
  no socket open. It checks each request's Standard Webhooks signature with `secret`, which defaults
  to `WARDRIK_WORKER_SECRET` and takes a list while you rotate it. The deployment lists your app's
  URL under `workers:` in `config.yaml`.
- The reference for `calls` says that it returns an empty list while the agent is asleep, with
  wardrik_daemon 0.1.43 or later.
- A request that the server answers with `503` and a `Retry-After` header, as when an agent is busy
  starting, is sent again after that many seconds, up to 2 times. `maxRetries` in `new Wardrik()`
  changes how many times, and `0` turns it off.

## 0.1.32 (2026-12-27)

- `context.user` is the person's ID as your app names it, as `cust_42`, when the
  worker runs with an app token and the server is wardrik_daemon 0.1.42 or later. A worker that
  runs with a `user:` token gets the whole ID, as `acme/@ana`.
- `wardrik.as(id).exportData()` reads everything the deployment holds about a person, one line at
  a time, and `eraseData()` deletes it. `person.export` and `person.erase` are the operations
  underneath.
  They need wardrik_daemon 0.1.42 or later.

## 0.1.31 (2026-12-27)

- A tool takes `openWorld: true` when every result holds content from strangers, such as web pages,
  and `context.label("outside")` labels a single result. After such a result, the agent's gated calls
  need a person's approval, unless the policy lists them under `allow_after`. A `ToolOutcome` from
  `callTool` has the call's `labels`.
- A tool takes `execute`, which mirrors a Ruby tool's `execute` method. `run` still works.
- A tool's context can `deny` a call, or `confirm` it with a person first, and a tool takes `before`
  functions for those rules. The context also has the call's `id`, `conversation`, `user`, `metadata` and
  `confirmed`. `callTool` from `@wardrik/sdk/testing` calls a tool in a test.
- A message to ask takes `metadata`, data that your app attaches for its own tools. The model doesn't
  read it, and a tool worker gets it with each call in the run.
- A decision's `cause` can be `tool`: the tool itself asked a person to confirm the call.

## 0.1.30 (2026-12-27)

- The event type `wardrik.interrupt.decided`, which the audit log has for each approval and denial.

## 0.1.29 (2026-12-26)

- In `@wardrik/sdk/ai`, a tool call that a person denies ends in the `output-denied` state. Before, its
  state changed to `output-error` when the server completed the denied call.

## 0.1.28 (2026-12-26)

- `TriggerDefinition` has `history`, `"keep"` or `"clear"`. With `"clear"`, each run starts in a new
  conversation with no history.

## 0.1.27 (2026-12-26)

- `agents.list` and `agent.read` give the `channels` an agent's definition names.

## 0.1.26 (2026-12-26)

- `agents.list`, `agent.read`, `interrupts.list` and `agents.find` give each agent's `display_name`.

## 0.1.25 (2026-12-26)

- The description of `config.save` says which changed settings restart the deployment.
- `wardrik.message.completed` names the provider of the model that answered in `provider.name`, so an
  agent whose `model` is an endpoint, or whose call moved to a fallback, shows the model it used.

## 0.1.24 (2026-12-26)

- `password.set` sets the admin's password.
- `audit.list` takes `order`, `"oldest"` or `"newest"`, and `ending_before`.

## 0.1.23 (2026-12-25)

- `failures.get` reads a failure that had no plain words, by the key its message gave.

## 0.1.22 (2026-12-24)

- A channel takes `joining`, the message shown to a member it doesn't map to a user.

## 0.1.21 (2026-12-24)

- `new Wardrik()` takes the token from the URL, as in `https://wdk_...@agents.example.com` or
  `https://:wdk_...@agents.example.com`, so `WARDRIK_URL` alone reaches a server. The token is
  sent as `Authorization: Bearer`.
- `computers.prepare(owner, name)` runs a computer's setup now, so that agents' computers start in
  seconds.

## 0.1.20 (2026-12-24)

- `AgentDefinition` has `timezone`, the IANA time zone the agent works in.

## 0.1.19 (2026-12-24)

- A channel takes `api_url`, where a Discord channel calls Discord's API.

## 0.1.18 (2026-12-23)

- A channel's `type` is `slack` or `discord`.

## 0.1.17 (2026-12-23)

- Suggestions: `suggestions.list`, `suggestions.get`, `suggestions.put`, `suggestions.accept` and
  `suggestions.decline`, with their types.
- The types' descriptions no longer name the product. `ConfigInput` has `name`, the name that
  people see for the deployment.

## 0.1.16 (2026-12-22)

- A workflow run can be `pending`, and has `group`, its concurrency group.
- An ask takes `call`, with a `tool` and its `arguments`, for the agent to call without its model.
- A pack preview lists the pack's `workflows`.
- A workflow run has `trigger`, and a workflow entry `saved_by`.
- `workflowRuns.stats(owner, name)` returns how the newest 50 ended runs of a workflow went, job by
  job and step by step. Each step of a workflow run has `started_at`, `finished_at` and `usage`.
- `workflowRuns.streamGet(owner, run)` returns a `WorkflowRunStream`: the run as it is, then the
  run again each time it changes. It reconnects after a drop. `ChangeStream` is the class that
  `TimelineStream` and `WorkflowRunStream` share.
- A workflow run's jobs have `name`, `needs`, `send_back` and `sent_back`.
- Workflows: `workflows.list`, `workflows.get`, `workflows.put`, `workflows.check`,
  `workflows.remove` and `workflows.run`, and `workflow_runs.list`, `workflow_runs.get`,
  `workflow_runs.cancel` and `workflow_runs.rerun`, with their types.

## 0.1.15 (2026-12-22)

- A trigger's `webhook.when` is one expression on `event`, the request's JSON body, such as
  `"event.action == 'opened'"`, not a list of policy conditions.

## 0.1.14 (2026-12-22)

- A pack preview's `missing` can list `credentials` and `channels`.

## 0.1.13 (2026-12-22)

- A trigger's `webhook` takes `verify: "hmac"`, with `header` and an optional `prefix`.
- `packs.preview` and `packs.install` show what installing a pack would do and install it.
- `packs.preview` and `packs.install` take `as` and `prefix`, which rename the pack's agents.

## 0.1.12 (2026-12-21)

- `Ask` takes `private`, which makes a new conversation private to the sender. `Conversation` has
  `participants`, and its `title` is optional: a private conversation's title shows only to its
  participants. `MessageCreatedData` has `private`.
- `ask` takes `context`: what your app knows about what the person is doing, such as the page they
  are on. The agent reads it after the message. The conversation and its title show only the
  message.

## 0.1.11 (2026-12-20)

- `newConversationId()` returns an ID for a new conversation, in the form the daemon uses.
- `interrupts.list` entries and the agents of `deployment.runtime` have `title`.
- `conversations.list` lists conversations with their titles. `agents.list` lists each agent once,
  with `conversations` and `last_message_at`. `MessageCreatedData` has `via`.
- `Ask` takes `action`, the A2UI action of a click on a surface the agent showed, and `data_model`,
  the surface's data model. `MessageCreatedData` has the `action`.

## 0.1.10 (2026-12-20)

- A server's input takes `timeout`, `max_result_bytes`, `gated` and `cost`.
- A run's steps include `decision` steps: who approved or rejected a call that waited, and their
  note or reason. The AI SDK messages leave them out.

## 0.1.9 (2026-12-20)

- Each waiting call has `run`, `since` and `asked`. Each `doing` entry has `run` and `since`.
- `agent.timeline` takes `through`, an item ID, and returns that item and the items before it.
- Making an agent takes `from`, the ID of another agent of the org to make it from.
- `agent.runs` takes `all_conversations`, and each run has `conversation`.
- `agent.runs` takes `trigger`, and each run has `triggers`. Each running call has `run`.

## 0.1.8 (2026-12-19)

- `agent.streamTimeline({ limit })` returns a `TimelineStream`: the newest page, then the items each
  change touches, a clear, or a piece of streamed text, as `TimelineChange`s. Each reconnect starts
  from a fresh page.
- `AgentDefinition` has `keep_reasoning` and `approval_timeout`.
- A run in `wardrik.run.started` has `triggers`.
- The saved settings' `defaults` have `notify`.
- `agent.timeline(input, options)` takes `limit` and `before` in `input`, to read a conversation one
  page at a time, and its result has `more`. Call options such as `signal` move to the second
  argument: `agent.timeline({}, { signal })`.

## 0.1.7 (2026-12-17)

- `client.channels` lists, saves and removes the chat apps of an org or the deployment.
- `config.save` takes `events`, where agents' events are posted.
- `client.computers` lists, saves and removes the computers that an owner's agents work in.
- `client.apis` lists, saves and removes the HTTP APIs that an owner's agents call.
- The result of `agent.resolved` has `capabilities`.

## 0.1.6 (2026-12-17)

- `AgentDefinition` has `tools_on_demand`. Set it to `false` to send all the agent's tools with every
  model call.
- `servers.put` no longer takes `knowledge`. List the server in an agent's `tools` instead.

## 0.1.5 (2026-12-16)

- `servers.put` takes a broker's credential as `auth`.

## 0.1.4 (2026-12-16)

- `servers.put` takes `trusted`.
- `client.knowledge` lists, reads, searches, writes and deletes the files an owner shares with agents.
- `servers.put` and an agent definition take `knowledge`.

## 0.1.3 (2026-12-16)

- `client.health.check()` returns the daemon's checks, and the secrets that the deployment needs and
  doesn't have.
- The result of `client.config.read()` has `schema`, which describes the settings that you can save.

## 0.1.2 (2026-12-16)

- `prices.list`, `prices.put` and `prices.remove` read and change what models cost.
- `client.config.read()` and `client.config.save()` read and save the daemon's settings.

## 0.1.1 (2026-12-15)

- An agent definition's `compaction` takes `model` and `model_options`. `ModelOptions` is exported
  as a type.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- The docs for a server's `only` and `except` say that they take globs.

## 0.1.0-rc.20 (2026-12-14)

- `deployment.activity` says whether an agent is busy, since when, and when work is next due.
- A server in `servers.list` has `settings`: what it was saved with, as `servers.put` takes it.
- Breaking: `servers.put(owner, name, input)`, `notifyTargets.put(owner, name, input)` and
  `providers.put(owner, name, input)` replace `add(owner, input)`. Each adds the item, or
  replaces the owner's item with that name.
- `docs.search` and `docs.read` search and read Wardrik's documentation.
- `agent.definition()` resolves `source`. It is `config` for an agent that a file declares, and
  `runtime` for an agent defined through the API.
- A policy entry has `agents`: the agents that use the policy, each with its `id` and `name`.
- `wardrik.as(user)`, and the `user` option, act for one of your app's people with an app
  token. The person's ID is sent in the `Wardrik-User` header.
- The daemon's own operations: `agents.create` and `agents.find`, `tokens.list`, `tokens.create`,
  `tokens.revoke` and `tokens.web`, `ceilings.list` and `connections.pair`. The Wardrik daemon and
  Wardrik Cloud serve them.
- `@wardrik/sdk/ai` serves an agent to the AI SDK's `useChat`: `toUIMessageStream`,
  `toUIMessageStreamResponse` and `loadUIMessages`. `ai` 7 is an optional peer dependency.
- The `policies.*` operations, and the `wardrik.policy.saved` and `wardrik.policy.removed` events.
- The `agent.policy_replay` operation.
- `wardrik.tool_call.decided` can have `resources`, `annotations` and `labels`.

## 0.1.0-rc.19 (2026-12-11)

- The `wardrik.tool_call.decided` event type. `wardrik.evaluation.completed` can have
  `questions`, and `wardrik.interrupt.resolved` can have `interrupt.tool_call_id`.

## 0.1.0-rc.18 (2026-12-11)

- A worker's tool can set `maxResultBytes` for how much of its answer the model reads. It
  defaults to 64 KiB.

## 0.1.0-rc.17 (2026-12-10)

- `triggerPause` and `triggerResume` on an agent. A definition has `paused`, and a trigger can
  have `max_failures`.
- `wardrik.trigger.paused` and `wardrik.trigger.resumed` event types.
- A worker's tool can set `timeout`, in milliseconds, for how long Wardrik waits for its answer.

## 0.1.0-rc.16 (2026-12-09)

- An agent's `status` can be `crashed`, with `crashed_at`.
- An event's `type` can be a host's own, and its `dataschema` is optional.
- `message.created` events can carry `trigger`.

## 0.1.0-rc.15 (2026-12-07)

- `last_runs` on an agent's definition: when each trigger last ran, and how the run went.

## 0.1.0-rc.14 (2026-12-04)

- `instructionsSet`, `contextSet`, `notifySet` and `describe` on an agent. Each changes one part
  of its definition.

## 0.1.0-rc.13 (2026-11-25)

- Types for the `wardrik.run.rated` and `wardrik.prompts.suggested` events.

## 0.1.0-rc.12 (2026-11-24)

- `AgentDefinition.triggers` is `TriggerDefinition[]`, and `notify` takes a list of routes.

## 0.1.0-rc.11 (2026-11-19)

- `when` on webhook trigger definitions, and the `unmatched` status of `TriggerFiredData`.

## 0.1.0-rc.10 (2026-11-16)

- `ask_in` on trigger definitions.

## 0.1.0-rc.9 (2026-11-15)

- `EvaluationCompletedData` for `wardrik.evaluation.completed`.

## 0.1.0-rc.8 (2026-11-14)

- `notify.judge` on agent definitions, and `NoticeHeldData` for `wardrik.notice.held`.

## 0.1.0-rc.7 (2026-11-13)

- `notifyTargets.list()`, `notifyTargets.add()` and `notifyTargets.remove()`, now in Wardrik's
  protocol.
- `connections.list()`, `connections.connect()` and `connections.disconnect()`, now in
  Wardrik's protocol.
- `servers.list()`, `servers.add()` and `servers.remove()`, now in Wardrik's protocol.
- `providers.list()`, `providers.add()` and `providers.remove()`, now in Wardrik's protocol.
- `secrets.list()`, `secrets.put()` and `secrets.delete()`, now in Wardrik's protocol.
- `agent.memorySearch()` finds the agent's files that best answer some words.
- `AgentSummary` and `AgentSnapshot` have `description` and `model`. Reading events takes
  `order` and `before`.
- `TriggerDefinition` has `at` and `next_at`.
- An agent's `status` can be `unreadable`, with `problem`. `AgentSnapshot` has `reset`.

## 0.1.0-rc.6 (2026-11-11)

- `AgentDefinition` has `digest`.
- `agent.files()`, `file()`, `filePut()` and `fileDelete()` list, read, write and delete an
  agent's files.
- `agent.runtime`, `agent.resolved` and `deployment.runtime`, regenerated from wardrik_protocol,
  with its rewritten operation descriptions.
- `version` matches `package.json`. 0.1.0-rc.5 still said 0.1.0-rc.4. A test now checks it.

## 0.1.0-rc.5 (2026-11-06)

- `Interrupt.arguments`: the arguments of the call a person decides on.

## 0.1.0-rc.4 (2026-11-04)

- `TriggerDefinition.overlap` takes `"settle"`.
- `AgentDefinition.model_options`: `temperature`, `top_p`, `max_tokens`, `reasoning_effort`, and
  the model call's timeouts in seconds.
- `AgentDefinition.retries` documents `Retry-After`.

## 0.1.0-rc.3 (2026-11-03)

- A timeline's run has `subagent` steps.

- `agents.list` takes `limit` and `after`, and resolves to `{ agents, next }`, not the list.
- `listen`, `events.list` and `events.head` take `agents`, required: they read only the agents
  named.

## 0.1.0-rc.2 (2026-11-02)

- `wardrik.agent(id, { conversation })` acts on one of an agent's conversations. Its `stream` and
  `reply` follow that conversation.
- `wardrik.run` takes `conversation` for operations that act on one.
- Events carry `agent` and `conversation`. `agents.list` and `interrupts.list` items carry
  `conversation`.
- Event types `wardrik.provider.added`, `wardrik.provider.removed`, `wardrik.notify_target.added`
  and `wardrik.notify_target.removed`.

### Breaking

- Removed `tokens.*`, `secrets.*`, `ceilings.list`, `mcpServers.*` and `connections.*`, their types,
  and the `wardrik.token.*` events.
- An agent ID is any string. The SDK sends it as one URL-encoded path segment.
- Pass a conversation as `conversation`, not as part of the agent ID.
- `agents.list`, `agents.forget`, `agents.cancel`, `interrupts.list`, `events.list`, `events.head`
  and `wardrik.listen` filter by `agents`, a list of agent IDs, in place of `resources`.
- `ToolContext.agent` is the calling agent's ID, a string. `CallingAgent` is gone.
- `events.list` and `agent.events` pages hold `WardrikEvent`s, typed by `type`, as streams do.
- The `wardrik.ceiling.reached` event type is gone.
- An agent definition's `workspace.shared` entries name an `agent`, not a `tree`.
- `agents.list` items and `agent.read`'s `agent` have no `name`.

## 0.1.0-rc.1 (2026-10-30)

- `Wardrik`, a client for Wardrik's HTTP API, configured from `WARDRIK_URL` and `WARDRIK_TOKEN` or
  its options.
- A generated method for every operation in the protocol's `openapi.json`, and `run` for any by
  its ID.
- `ask`, `stream` and `reply`, to ask an agent and follow the run that answers.
- `WardrikEvent`, a union of the protocol's CloudEvents that narrows `data` by `type`.
- Event streams that reconnect after any drop, resuming after their cursor.
- Tools from your own process: `tool` with a `zod` input, and `work`, which offers them over a
  WebSocket. Each call gets an idempotency key, an abort signal and `cost`.
- `WardrikError`, with the HTTP status, the error type and the request ID.
- Node 22.18 or later, Bun or Deno.
