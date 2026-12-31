# Changelog

## Unreleased

## 0.1.31 (2026-12-30)

- The description of an agent definition's `digest` says which conversations find a digest.

## 0.1.30 (2026-12-29)

- The pages of the modules that manage policies, MCP servers, secrets, workflows and other settings start with what
  the module is for and how it relates to a web app. The README lists what to read next.

## 0.1.29 (2026-12-29)

- `notify_target_input` takes a `channel` and a `room` instead of a `url`, and `notify_target` has both.
  `Wardrik.NotifyTarget` has `:channel` and `:room`. `wardrik.notify_target.added` has them for a room,
  and has no `url` then.

## 0.1.28 (2026-12-29)

- Each module's page says what the module is part of, and links to the guide that introduces it.

## 0.1.27 (2026-12-28)

- `workflow_entry` has `jobs`: each job's `id`, `name`, `needs`, `if`, `send_back` and steps. A
  `workflow_run` job has `if`. `Wardrik.WorkflowEntry` has `:jobs`.
- `workflow_run` has a required `title`. `Wardrik.WorkflowRun` has `:title`.
- `workflows.secrets` answers a `workflow_secrets`. `Wardrik.WorkflowSecrets` reads it.

## 0.1.26 (2026-12-28)

- Operation, event and schema descriptions say the concrete thing instead of ", as …", for example
  "in the shape of a policy file". The Hex description now reads "CloudEvents for its events and
  OpenAPI for its operations".
- New interrupt reason `tool_challenge`, with `phrase`, the phrase that the person types to approve
  the call. `approve` and `decisions` take `phrase` for such a call.
- New decision cause `app`, for an app policy that a worker serves.
- A webhook request that fails its check is described as returning `not_found` in its own sentence,
  and examples in the docs are introduced with "such as".
- The `through` parameter of `agent.timeline` is described with `before`: a read with both returns
  the items that both allow.
- `agent.calls` is described as returning an empty list while the agent is asleep. Before, it was
  described as returning `not_found`.

## 0.1.25 (2026-12-27)

- `memory_total_bytes` in `deployment.runtime` is described as the memory available to the node,
  which is the container's memory limit when one is set. Before, it was described as the
  machine's total memory.
- Deprecated: `Wardrik.Server`'s `offer/2` callback. Define `offer/1`, which takes a
  `Wardrik.Server.Offer` that holds the worker's scope and tools and `since`, the time the worker
  connected. A module that still defines only `offer/2` keeps receiving offers through an adapter,
  without `since`, and the HTTP endpoint logs a warning when it starts. A later 0.x release
  removes `offer/2` and the adapter.
- New event in the audit: `wardrik.person.erased`, when someone erases what the deployment held
  about a person. It counts what was removed, and never says what it held.

## 0.1.24 (2026-12-27)

- A message to ask takes `metadata`, data that your app attaches for its own tools. The model doesn't
  read it, and a tool worker gets it with each call in the run.
- A decision's `cause` can be `tool`: the tool itself asked a person to confirm the call.

## 0.1.23 (2026-12-27)

- The event `interrupt.decided`, which the audit has for each call that someone approves or rejects.

## 0.1.22 (2026-12-26)

- A trigger definition takes `history`, `keep` or `clear`. With `clear`, each run starts in a new
  conversation with no history.

## 0.1.21 (2026-12-26)

- `agents.list` and `agent.read` give the `channels` an agent's definition names, as `Wardrik.Agent`'s
  `:channels`.

## 0.1.20 (2026-12-26)

- `Wardrik.Agents.list/2` gives the `:problem` of an agent that is `:unreadable`. It was always `nil`.
- `agents.list`, `agent.read` and `interrupts.list` give each agent's `display_name`, as `Wardrik.Agent`'s
  `:display_name` and `Wardrik.Interrupt`'s `:agent_name`.

## 0.1.19 (2026-12-26)

- `wardrik.message.completed` names the provider of the model that answered in `provider.name`, so an
  agent whose `model` is an endpoint, or whose call moved to a fallback, shows the model it used.

## 0.1.18 (2026-12-26)

- `audit.list` (`GET /v1/deployment/audit`) takes `order`, `oldest` or `newest`, and `ending_before`, the
  sequence number to read before with `order=newest`.

## 0.1.17 (2026-12-25)

- `failures.get` (`GET /v1/deployment/failures/{key}`) reads a failure that had no plain words, by
  the key its message gave, with `Wardrik.Failures.get/2` and `Wardrik.Failure`. The action is
  `failure.read` on the deployment.

## 0.1.16 (2026-12-24)

- An agent definition takes `timezone`, the IANA time zone the agent works in. A trigger without a
  `timezone` of its own reads its times in the agent's time zone, which defaults to the deployment's.

## 0.1.15 (2026-12-23)

- Suggestions: `suggestions.list`, `suggestions.get`, `suggestions.put`, `suggestions.accept` and
  `suggestions.decline`, which `Wardrik.Suggestions` calls, and which answer `Wardrik.Suggestion`.
  Their subject is `suggestion`, held by its owner, with the actions `suggestion.read`,
  `suggestion.put` and `suggestion.decide`.
- The events `suggestion.made` and `suggestion.decided`.
- The schemas' descriptions no longer name the product. They say "the deployment", since a
  deployment may run under a name of its own.

## 0.1.14 (2026-12-22)

- A `%Wardrik.WorkflowRun{}` can be `:pending`, and has `group`, its concurrency group.
- An ask takes `call`, with a `tool` and its `arguments`, for the agent to call without its model.
- `Wardrik.Workflows.deliver/2`, over HTTP `POST /v1/owners/{owner}/workflows/{name}/hook`, passes
  a webhook request to a workflow's `on.webhook`. `Wardrik.WorkflowEntry` has `saved_by`, and
  `Wardrik.WorkflowRun` has `trigger`.
- `Wardrik.WorkflowRuns.stats/2` returns a `%Wardrik.WorkflowStats{}`: how the newest 50 ended runs
  of a workflow went, job by job and step by step.
- Each step of a `%Wardrik.WorkflowRun{}` has `"started_at"`, `"finished_at"` and `"usage"`.
- `Wardrik.WorkflowRuns.stream_get/2` follows a run: the run as it is, then the run again
  each time it changes, as `%Wardrik.WorkflowRun{}`.
- A workflow run's jobs have `name`, `needs`, `send_back` and `sent_back`.
- Workflows: `workflows.list`, `workflows.get`, `workflows.put`, `workflows.check`,
  `workflows.remove` and `workflows.run`, on the workflows an owner keeps, and
  `workflow_runs.list`, `workflow_runs.get`, `workflow_runs.cancel` and `workflow_runs.rerun`, on
  their runs. `Wardrik.Workflows` and `Wardrik.WorkflowRuns` call them, and answer
  `Wardrik.WorkflowEntry`, `Wardrik.WorkflowCheck` and `Wardrik.WorkflowRun`. Their subject is
  `workflow`, held by its owner.
- The events `workflow.saved` and `workflow.removed`.

## 0.1.13 (2026-12-22)

- A trigger's `webhook.when` is one expression on `event`, the request's JSON body, such as
  `"event.action == 'opened'"`. `Wardrik.Trigger.Webhook`'s `conditions` field is now `when`.

## 0.1.12 (2026-12-22)

- A trigger's `webhook` takes `verify: hmac`, with `header`, the header that holds the signature,
  and an optional `prefix`, the text before the signature.

## 0.1.11 (2026-12-21)

- `Wardrik.Scope` documents the context key `:acts_for`, the person whose private conversations
  the scope reads and writes.
- `agent.ask` takes `private`, which makes a new conversation private to the sender, as a channel
  does for a direct message. `message.created` carries it.
- `conversations.list` gives a private conversation's `participants`, and leaves out its `title`
  for anyone else.
- `agent.ask` takes `context`: what the app that sends the message knows about what the person is
  doing, such as the page they are on. The agent reads it after the message. The conversation and
  its title show only the message. `message.created` has it too.

## 0.1.10 (2026-12-20)

- `interrupts.list` entries and the agents of `deployment.runtime` have `title`, the title of the
  conversation they are in.
- `conversations.list`, at `GET /v1/conversations`, lists conversations with their titles, the one
  with the latest message first. It finds them by agent, by sender, and by words in the title.
- `agents.list` lists each agent once, with `conversations`, a count, and `last_message_at`. Its
  `status` is the most pressing of its conversations', and `pending` counts all of them. It no
  longer lists a row for each conversation.
- `message.created` has `via`, what sent the message for its sender, such as `{"channel": "slack"}`.
- `Wardrik.Conversation.new_id/0` returns an ID for a new conversation.
- `ask` takes `action`, the A2UI 1.0 action of a click on a surface that the agent showed, and
  `data_model`, the data model of a surface that asks for it.

## 0.1.9 (2026-12-20)

- A server's input takes `timeout`, `max_result_bytes`, `gated` and `cost`.
- A run in the timeline has a `decision` step for each answer to a call that waited for approval,
  with `decision`, `name`, `by`, `note` and `reason`.

## 0.1.8 (2026-12-20)

- An entry of `GET /v1/interrupts` has `run`, `since` and `asked`. `Wardrik.Interrupt` has them
  too, when `interrupts.list` returns it.
- A `doing` entry has `run`, and `since` for every kind of entry.
- The timeline routes take `through`, an item ID: they return that item and the items before it.
- `GET /v1/agents/{agent}/runs` takes `all_conversations`. Each run has `conversation`.
- `GET /v1/agents/{agent}/runs` takes `trigger`. Each run has `triggers`.
- A running call has `run`, the ID of the run it's part of.

## 0.1.7 (2026-12-19)

- An agent definition takes `approval_timeout`: the seconds a turn waits for a person to answer
  before Wardrik rejects its pending calls, or `infinity`. It wins over the server's setting.
- A run has `triggers`: in `wardrik.run.started`, the names of the triggers that sent the messages
  the run answers.
- `agent.timeline` streams with `Accept: text/event-stream`: the newest page first, then the items
  each change touches, a clear, or a piece of streamed text. `Wardrik.Agent.stream_timeline` returns
  those changes as maps.
- An agent definition takes `keep_reasoning`. Set it to `true` to keep the model's reasoning in the
  agent's history after each turn.
- `agent.timeline` takes the `limit` and `before` query parameters, to read a conversation one page
  at a time. The timeline has a `more` field that says whether older items remain.

## 0.1.6 (2026-12-17)

- New events: `wardrik.channel.saved` and `wardrik.channel.removed`.
- `agent.resolved` has `capabilities`, the names of the tools that the resolver gives the agent.
- New events: `wardrik.computer.saved`, `wardrik.computer.removed`, `wardrik.api.saved` and
  `wardrik.api.removed`.

## 0.1.5 (2026-12-17)

- An agent definition takes `tools_on_demand`. Set it to `false` to send all the agent's tools with
  every model call.
- `servers.put` no longer takes `knowledge`. List the server in an agent's `tools` instead.

## 0.1.4 (2026-12-16)

- `servers.put` takes `{"broker": {"credential": name}}` as `auth`, and a server's `auth` can be
  `broker`.

## 0.1.3 (2026-12-16)

- `servers.put` takes `trusted`. Set it to `true` if you trust what the server returns. An agent that
  reads the server's results can then still call its gated tools without approval. The
  `wardrik.server.added` event says when a server is saved as trusted.
- `knowledge.list`, `knowledge.read`, `knowledge.search`, `knowledge.put` and `knowledge.delete` read
  and write the files an owner shares with agents, at `/v1/owners/{owner}/knowledge`.
  `Wardrik.Knowledge` runs them. New events: `wardrik.knowledge.written` and
  `wardrik.knowledge.removed`.
- `servers.put` and an agent definition take `knowledge`.

## 0.1.2 (2026-12-16)

- `prices.list`, `prices.put` and `prices.remove` read and change what models cost, at
  `/v1/deployment/prices`. `Wardrik.Prices` runs them and `Wardrik.Price` is what they return. New
  events: `wardrik.price.saved` and `wardrik.price.removed`.
- New event in the audit: `wardrik.config.saved`, when someone saves the deployment's settings.

## 0.1.1 (2026-12-15)

- An agent definition's `compaction` takes `model` and `model_options`.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- `Wardrik.Reply.quiet?/1` returns `true` when the last line of an answer is `NO_REPLY` and nothing
  else. Before, `NO_REPLY` had to be the whole answer, so an agent that wrote notes above it still
  notified its notify targets.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.23 (2026-12-14)

- `deployment.activity` (`GET /v1/deployment/activity`) answers `busy`, `since` and `next_at`,
  as `Wardrik.DeploymentActivity`.
- `server` has `settings`: what a server saved at runtime was saved with, as `servers.put` takes
  it. `Wardrik.MCPServer` has `:settings`.
- Breaking: `servers.put`, `notify_targets.put` and `providers.put` replace `servers.add`,
  `notify_targets.add` and `providers.add`. They are `PUT /v1/owners/{owner}/servers/{name}`,
  `PUT /v1/owners/{owner}/notify_targets/{name}` and `PUT /v1/owners/{owner}/providers/{name}`,
  and answer `200`. The name is in the path, so `server_input`, `notify_target_input` and
  `provider_input` no longer have `name`. The actions are `mcp_server.put`, `notify_target.put`
  and `provider.put`.
- `agent.definition` answers `source`. It is `config` for an agent that a file declares, and
  `runtime` for an agent defined through the API.
- A policy entry has `agents`: the agents that use the policy, each with its `id` and `name`.
- The `owner` parameter takes `me` for the caller.
- `policies.list`, `policies.check`, `policies.put` and `policies.remove`, with `policy_entry`,
  `policies`, `policy_input` and `policy_check`, and the events `wardrik.policy.saved` and
  `wardrik.policy.removed`.
- `agent.policy_replay`, with its input `policy_replay` and its answer `policy_replayed`.
- `tool_call.decided` can have `resources`, `annotations` and `labels`.

## 0.1.0-rc.22 (2026-12-11)

- `tool_call.decided` events, with a `decision`: its `effect`, `cause`, `message`, `rule` and
  `policy`.
- `evaluation.completed` can have `questions`, and `interrupt.resolved`'s `interrupt` can have
  `tool_call_id`.

## 0.1.0-rc.21 (2026-12-10)

- `agent.trigger_pause` and `agent.trigger_resume` pause and resume one of an agent's triggers.
  A definition read has `paused`: each paused trigger by name, with its `reason`.
- A trigger can have `max_failures`: how many failed runs in a row pause it.
- `trigger.paused` and `trigger.resumed` events.
- `interrupt.resolved` can have the decision `expired`, when nobody answered in time.
- Requires `wardrik_core` 0.1.0-rc.19.

## 0.1.0-rc.20 (2026-12-09)

- An event's type can be a host's own, such as `my_app.refund.issued`, outside `wardrik.`. Such
  an event has no `dataschema`.
- `message.created` can carry the `trigger` that asked.
- An agent's `status` can be `crashed`, with `crashed_at` and a `problem` naming the kind of crash.
  Only reading one agent says so, not lists.
- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.19 (2026-12-07)

- A definition read has `last_runs`: when each trigger last ran and its `status`, by name.
  `nothing_new` is a run whose source found nothing new to ask about.
- `Wardrik.Reply.text/1` returns the text of the last assistant message that has text. Before, it
  joined the text of every assistant message.

## 0.1.0-rc.18 (2026-12-04)

- New operations `agent.instructions_set`, `agent.context_set`, `agent.notify_set` and
  `agent.describe`. Each changes one part of an agent's definition and keeps the rest. Their
  inputs are `agent_instructions`, `agent_context`, `agent_notify` and `agent_description`.
- `agent.trigger_set` and `agent.trigger_remove` have their own `x-wardrik-action`, named after
  the operation. Before, both were `agent.define`.
- A definition's `context` and `notify` refer to `defs#/$defs/context` and `defs#/$defs/notify`.

## 0.1.0-rc.17 (2026-12-02)

- `Wardrik.Notice.describe/1` describes a notice in plain words, such as
  `"A turn failed: It timed out."`.

## 0.1.0-rc.16 (2026-11-25)

- `wardrik.run.rated`: a person rated a run's reply `positive` or `negative`.
- `wardrik.prompts.suggested`: a middleware suggested questions the person might ask next.

## 0.1.0-rc.15 (2026-11-24)

- A definition's `triggers` refer to `trigger_definition`, so a webhook's `when` is taken in
  definitions.
- `notify` takes a list of routes; the route schema is `defs#/$defs/notify_route`.
- `Wardrik.Reply.quiet?/1`: an answer of `NO_REPLY`.

## 0.1.0-rc.14 (2026-11-19)

- `Wardrik.Notice` has `name`, the agent's display name, and its JSON payload carries it.
  `Wardrik.Notice.list_events/0` returns each notice kind's event type.

## 0.1.0-rc.13 (2026-11-19)

- A webhook trigger's `when`: conditions on the request, as a policy's, that a request must match
  for the agent to be asked.
- `trigger.fired` says `unmatched` for a request that didn't match.

## 0.1.0-rc.12 (2026-11-16)

- A trigger's `ask_in` names the conversation each run asks the agent in.
- `hook.broker` (`POST /v1/broker`): a credential broker reports a credential granted or
  revoked.
- **Upgrading:** the `Wardrik.Channel.Installations` callback `owned/2` is
  `list_installations/2`. `Wardrik.Definition.named/1` is `name_triggers/1`.

## 0.1.0-rc.11 (2026-11-15)

- `wardrik.evaluation.completed`: a judge model's answers, usage and cost.
- A tool call's `cost` is what the tool reported, without a judge's.

## 0.1.0-rc.10 (2026-11-14)

- A definition's `notify` takes `judge`: `question`, `send` and `model`.
- `wardrik.notice.held`, for a finished turn's answer a judge held back.

## 0.1.0-rc.9 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8. `Wardrik.Scope` names its principal as `Wardrik.Principal`.

## 0.1.0-rc.8 (2026-11-13)

- `notify_targets.list`, `notify_targets.add` and `notify_targets.remove`, with
  `Wardrik.NotifyTargets` and `Wardrik.NotifyTarget`.
- `connections.list`, `connections.connect` and `connections.disconnect`, with
  `Wardrik.Connections`, `Wardrik.Connection` and `Wardrik.Connecting`.
- `servers.list`, `servers.add` and `servers.remove`, with `Wardrik.Servers`,
  `Wardrik.MCPServer` and `Wardrik.ServerAdded`. `agent_resolved` servers carry an `owner`.
- `providers.list`, `providers.add` and `providers.remove`, with `Wardrik.Providers` and
  `Wardrik.OAuthApp`.
- `secrets.list`, `secrets.put` and `secrets.delete`, with `Wardrik.Secrets` and
  `Wardrik.SealedSecret`. An operation's subject can be what an owner holds, as `"secret"`,
  authorized on `{:secret, owner}`.
- `agent.memory_search`, at `GET /v1/agents/{agent}/memory`, answers `Wardrik.MemoryHit`s.
- An agent, listed or read, has `description` and `model`.
- `events.list` and `agent.events` take `order` and `before`.
- A trigger's `at` runs it once. `agent.trigger_set` returns `next_at`.
- An agent's `status` can be `unreadable`, with `problem` saying why its saved state can't be
  read. `agent.define` answers `reset` when it started such a state over.

## 0.1.0-rc.7 (2026-11-11)

- `digest` in an agent's definition turns off or on the digest it writes of each conversation
  before it sleeps. On by default.
- `agent.files`, `agent.file`, `agent.file_put` and `agent.file_delete` list, read, write and
  delete the files in an agent's workspace. Writes and deletes are recorded as
  `wardrik.file.written` and `wardrik.file.removed`. See `Wardrik.AgentFile`.
- An operation's input describes an agent or conversation ID by what it is. The note on URL
  encoding stays with the HTTP parameter.

## 0.1.0-rc.6 (2026-11-11)

- `deployment.runtime` returns resource use for each node: memory by type, memory the OS
  reports, processes grouped by the module that runs them, processes, ports, atoms and ETS
  tables against their limits, scheduler use, run queue, reductions, garbage collection, I/O,
  versions and, with os_mon, CPU load, memory and disks. It also returns the running agents that
  use the most memory.
- `deployment.nodes` counts the agents on the nodes that are `running`, `idle` and `parked`.
- `agent.runtime` returns a running agent's memory, mailbox size, process count and reductions.
- `agent.resolved` returns what the app gives an agent: who it works for, its policies, MCP
  servers and their tools, notify targets, channels and workspaces.

## 0.1.0-rc.5 (2026-11-06)

- `interrupt.arguments` holds the arguments of the call a person decides on. `name` names that call's tool, which for a coding agent's request differs from the call that parked.

## 0.1.0-rc.4 (2026-11-04)

- `trigger_definition.overlap` takes `settle`, the default for clock and feed triggers. A trigger
  that fires while the agent waits on an unanswered interrupt cancels that turn, then sends its
  prompt.
- `agent.cancelled` has `trigger`, set when a trigger cancelled the turn.
- `agent_definition.model_options`: `temperature`, `top_p`, `max_tokens`, `reasoning_effort`, and
  the model call's timeouts in seconds. No other keys.
- `agent_definition.retries` documents `Retry-After`.

## 0.1.0-rc.3 (2026-11-03)

- A timeline's run has `subagent` steps: a task handed to a delegate, with what it answered.

- `events.list` and `events.head` read only the agents named: `agents` is required.

- `agents.list` takes `limit` and `after`, and answers `next`, the cursor after the page. Without
  `limit`, it lists every agent, as before.

## 0.1.0-rc.2 (2026-11-02)

- The events `wardrik.provider.added`, `wardrik.provider.removed`,
  `wardrik.notify_target.added` and `wardrik.notify_target.removed`.
- Each generated operation function's doc shows a call.
- An interrupt given as `interrupt:` names its own `agent` and `conversation`:
  `Wardrik.Agent.approve(scope, interrupt: interrupt)`.
- `openapi.json` describes what `hook.deliver`, `hook.deliver_with_secret` and
  `channel.deliver` take over HTTP: the request as the service sent it, in any content type.
  `x-wardrik-input` and `x-wardrik-output` give what the operation itself takes and answers.
- `agent.clear` is summarized as clearing a history. The agent and its other conversations stay.

### Breaking

- Behaviour callbacks take a request struct, then options. `Wardrik.Server`'s `run/1` and
  `stream/1` take a `Wardrik.Server.Request`, and `follow/2` a `Wardrik.Server.Follow`.
  `c:Wardrik.Channel.notify/2` takes a `Wardrik.Channel.Notification`.
  `Wardrik.Channel.Installations` callbacks take a `Wardrik.Channel.Installations.Request`.
- Secrets, ceilings, MCP servers and connections are no longer protocol operations.
  `Wardrik.Secrets`, `Wardrik.Ceilings`, `Wardrik.MCPServers`, `Wardrik.Connections` and their
  types and schemas are gone.
- The `wardrik.ceiling.reached` event and its schema are gone. Ceilings belong to the app that
  sets them.
- `agent_definition` no longer speaks of orgs, owners or `config.yaml`. Its example shares
  `agt_runbooks`.
- Statements and tokens are gone: `Wardrik.Statement`, `Wardrik.Tokens`, `Wardrik.Token`, the
  `tokens.*` operations and the `authenticate/2` callback.
- `Wardrik.Resource`, `Definition.principal/1` and the channel installation's
  `approvers` are gone. A notification names its `workspace`.
- `Wardrik.Scope.new/2` takes the server, then `:wardrik`, `:principal`, `:actor` and `:context`.
- Agent IDs are opaque: 1 to 255 characters, no control characters. `Wardrik.AgentID` is gone,
  and `agents.list` and `agent.read` no longer answer a `name`. `{agent}` in a route is one
  URL-encoded segment.
- A conversation is a field, not part of the agent ID. Operations on one take an optional
  `conversation`, and their routes sit under `/v1/agents/{agent}/conversations/{conversation}`.
  `WardrikProtocol.operation/1` gives that route as `:conversation`.
- Events carry `agent` and `conversation` attributes. A cursor encodes a list of
  `[agent, conversation, sequence]`.
- `agents.list`, `agents.forget`, `agents.cancel`, `interrupts.list`, `events.list`,
  `events.head` and `deployment.reload` take `agents`, a list of agent IDs, each with all its
  conversations.
- An operation with two or more path parameters takes one keyword list, including
  `conversation:`: `Wardrik.Agent.approve(scope, agent: "agt_1", interrupt: "call_1",
  conversation: "C1")`. That's `Wardrik.Agent`'s `approve/2`, `deny/2`, `kill/2`,
  `authorization/2`, `trigger_set/2` and `trigger_remove/2`, `Wardrik.Hook.deliver/2`,
  `deliver_with_secret/2` and `Wardrik.Channel.deliver/2`.
- `Wardrik.Agent.decide/2` takes one keyword list too, as `approve/2` and `deny/2` do:
  `decide(scope, agent: "agt_1", decisions: %{"call_1" => :approve}, conversation: "C1")`.
- An operation with one path parameter takes `conversation:` in its options:
  `Wardrik.Agent.ask(scope, "agt_1", "Hi", conversation: "C1")`.
- An operation's input takes only its own fields. Any other key raises `ArgumentError`.
- An operation with no fields of its own takes no input: `Wardrik.Agent.read(scope, "agt_1")`.
- `Wardrik.Interrupt`'s `agent_id` is `agent`. `Wardrik.Notice`, `Wardrik.Interrupt` and
  `Wardrik.Server.Follow` carry `conversation`.

## 0.1.0-rc.1 (2026-10-30)

- Wardrik's events as CloudEvents: a JSON Schema for each event type, and for the envelope.
- Every operation in one OpenAPI 3.1 document, by its `operationId`, with the action it needs, its
  effect and what it acts on.
- `WardrikProtocol.schema/1`, a schema with every `$ref` inlined, for any JSON Schema validator.
- `operations/0` and `operation/1`, each operation with one `input` schema across its path, query
  and body.
- `types/0` and `dataschema/1`, for every event type.
- Live events, like `message.delta`, marked `x-wardrik-live`: sent as they happen, never stored.
- The typed Elixir functions, like `Wardrik.Agent.ask/3`, that packages built on Wardrik call.
- `Wardrik.Server`, the behaviour for what runs Wardrik's operations.
