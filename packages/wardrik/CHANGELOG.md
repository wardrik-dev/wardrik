# Changelog

## Unreleased

- Breaking: Two runtimes in one VM can't use the same store and scope. The second one raises
  `ArgumentError` when it starts. Before, both started, and each took the other's agents and triggers.
  Give each runtime its own scope with `Wardrik.Store.scope/3`. The new guide
  "Run several runtimes" shows how.
- Breaking: A second `Wardrik.Store.Ecto` store with a different `:url` raises `ArgumentError` when it
  starts. Before, it used the first store's database without saying so. Give each store a `:repo` of
  your app instead.
- Two runtimes that renew the same person's sign-in at the same time no longer wait for each other.
- With Postgres, a runtime whose store comes from `Wardrik.Store.scope/3` also finds the agents to
  start again in as long as it has agents awake. Before, it listed every saved agent in its scope
  every 30 seconds. A store with a `:url` builds the index for this in the background when it starts.
  If you give a runtime a scoped store over your app's `:repo`, add a migration that runs version 4 of
  `Wardrik.Store.Ecto.Migration`. Without it, the store works as before.

## 0.1.41 (2027-01-01)

- The tool `suggest` tells agents to use `agents.create` for a new agent. Before, its description named
  only `agent.define`, which changes an agent that exists, so accepting the suggestion was refused.
- A store on disk gives back the space that deleted data leaves in its files. Every five minutes, each
  node shrinks the files where more than a quarter, and more than 16 MB, is free. Before, the files never
  shrank, so a small disk could fill up with free space. See `Wardrik.Store.EKV.Vacuum`.

## 0.1.40 (2026-12-30)

- A tool call that finished before a crash doesn't run again, and doesn't wait for a person. Its
  `tool_call.completed` event has `"replayed": true`.
- With Postgres, finding the agents to start again, such as those of a node that died, takes as long
  as the deployment has agents awake. Before, it listed every saved agent every 30 seconds. A store
  with a `:url` builds the index for this in the background when it starts. If you give the store your
  app's `:repo`, add a migration that runs version 3 of `Wardrik.Store.Ecto.Migration`. Without it,
  the store works as before.
- `Wardrik.Store.Adapter` has an optional callback, `c:Wardrik.Store.Adapter.awake_versions/2`.
- If a node stops while an agent runs a call that a person approved, the lists of waiting calls show the
  call after the restart, with the reason `in_doubt`. Before, a crash left the call waiting, and no list
  showed it.

## 0.1.39 (2026-12-30)

- Breaking: The digest of a private conversation is found only in the same person's private
  conversations. Before, digests were files in the agent's workspace, so an agent could bring up one
  person's private conversation with another person. The agent's file tools now show digests under
  `digests/shared/` and `digests/private/`, and can't change them. `agent.files`, `agent.file` and
  `agent.memory_search` no longer return digests, and an agent that shares the workspace doesn't see
  them. Digests that earlier releases wrote are moved when Wardrik starts, and the digests of
  conversations that no longer exist are deleted.
- An agent that belongs to a person reads that person's private conversations only while it works in a
  conversation private to them. Before, its `agents/*` and `ops/*` tools also read them in a shared
  conversation, such as a channel's thread, so its answer could show them to others.
- `agent.clear` and `Wardrik.Operations.Lifecycle.forget_conversation/2` also delete the conversation's
  digest.
- The main conversation and a conversation named `agent` no longer share one digest.
- `Wardrik.Workspace` takes `:mounts`, a module that adds trees of files for each conversation. See
  `Wardrik.Workspace.Mounts`.
- Retention checks up to 500 event logs in each read. Before, it read every log one at a time, so a
  pass over a million logs could take longer than the hour between passes.
- Wardrik starts faster with many conversations. It lists their records at once instead of reading
  each record.

## 0.1.38 (2026-12-29)

- The pages of more modules, such as `Wardrik.Compaction` and `Wardrik.Workflow`, start with what the module is for.

## 0.1.37 (2026-12-29)

- An owner's notify target can be a room in a channel. Give `Wardrik.NotifyTargets.put/2` a `:channel`
  and a `:room` instead of a `:url`. A user's room takes the place of another owner's target with the
  same name for that user's agents, and replies to a notice there go to the agent that sent it.
  The room gets no notice about a conversation that a channel already shows.
- Notify targets are stored in a new version of their format. An earlier release can't read a target
  that this release saves. Before you roll back, remove the targets that you saved with this release.

## 0.1.36 (2026-12-29)

- `Wardrik.Authorizer.AllowAll` allows every operation, and `Wardrik.Resolver.Nobody` assigns no
  agent to a user. Use them to try Wardrik before you write your own authorizer and resolver. Both
  options are still required.
- The guides start with five short pages that build one agent: ask a question, add a tool, require an
  approval, add the agent to your app, and connect it to your users. Every guide links to the next one.
- A new guide, "Run workflows", writes a workflow and runs it. Each module's page says what the module
  is part of, and links to the guide that introduces it.
- The modules in the sidebar are grouped by concept, in the order of the guides. Modules that most apps
  never call are in the last groups.

## 0.1.35 (2026-12-28)

- An agent that waits for a decision in a direct message on a chat channel posts the call there
  again, with its buttons. Before, the channel couldn't read the calls of a conversation that is
  private to its sender, so the agent waited and the chat showed nothing.
- A chat member who can't use an agent is told to ask an admin for access. Before, the chat app
  showed the agent's ID and said that there's no such agent.

## 0.1.34 (2026-12-28)

- The disk store's limit on its write-ahead logs also holds when two checkpoints of a shard meet.
  SQLite refuses a checkpoint while another one runs. Before, `Wardrik.Store.EKV.Checkpointer`
  skipped the shard then, and the log could stay above `:wal_size_limit` until a later try. Now the
  checkpointer asks again for up to a second.

## 0.1.33 (2026-12-28)

- `Wardrik.Store.EKV` finds how many shards a disk store has, so it opens a store with any count. A
  new node of a cluster uses the count of the nodes that run. A new store still has 8 shards, so
  that the previous release can open it. `:shards` sets another count for a new store.
- The disk store limits its write-ahead logs. Before, a log grew for as long as a shard took writes
  all the time, and a busy node could fill its disk. Now `Wardrik.Store.EKV.Checkpointer` starts a
  shard's log again when it is larger than `:wal_size_limit`, 64 MB unless set. On three local
  nodes that answered 128 messages at once for 15 seconds, a node's logs took 0.5 GB instead of
  2.7 GB. A disk that is slower than the writes now slows the writes down.
- `Wardrik.Store.S3` deletes up to 1,000 keys in each request, so event retention and forgetting an
  agent send far fewer requests. With 20 ms added to each request to a local MinIO, deleting 1,000
  keys took 0.1 s instead of 22 s.
- Saving an agent to S3 writes its new pages up to 16 at once and removes its old pages in one
  request. In the same test, a save that wrote and removed 4 pages took 67 ms instead of 198 ms.

## 0.1.32 (2026-12-28)

- `Wardrik.Store.Ecto` prepares each statement once for each connection, so Postgres no longer
  plans every read and write. On three nodes with 512 messages at once, Postgres used 40% less CPU
  for each reply. Reads by prefix use the primary key's index with a prepared plan too. In a test
  through PgBouncer in transaction mode, reads and writes worked with and without
  `max_prepared_statements`.
- Saving an agent to Postgres takes one statement and one commit, however many pages of its
  conversation changed. The state and its pages are written together or not at all. On three nodes
  with 512 messages at once, Postgres used 18% less CPU for each reply. With 64 at once, the median
  reply took 0.53 s instead of 0.56 s.
- On Postgres, event retention and forgetting an agent delete up to 1,000 keys in each statement,
  not one. Deleting 5,000 events took 12 ms instead of 2 s.
- `Wardrik.Store.save/3` writes a `Wardrik.Store.Save`, a value with the entries to add and remove
  with it, and `Wardrik.Store.delete_many/2` removes many keys. An adapter can implement the
  optional `c:Wardrik.Store.Adapter.save/3` and `c:Wardrik.Store.Adapter.delete_many/2` callbacks.
  Without them, the store writes and removes one key at a time, so existing adapters keep working
  unchanged.

## 0.1.31 (2026-12-28)

- On a cluster that keeps its store on disk, a node that starts an agent right after another
  node saved it reads that last save, with its whole conversation. Before, the node could read an
  older save, or miss pages of a long conversation, note the agent as unreadable and start it
  over. A save now writes each new page only where the page isn't there yet, before the state.
  A read that misses a page, or that DurableServer asks to be consistent, asks the store's nodes.
- `Wardrik.Store.lookup_consistent/2` reads a key as the store last wrote it, and returns
  `{:error, reason}` if too few of the store's nodes answer. An adapter can implement the
  optional `c:Wardrik.Store.Adapter.lookup_consistent/2` callback. Without it, a consistent read
  is a `lookup/2`, so existing adapters keep working unchanged.
- `agents: [max: n]` limits how many agents a deployment can define. Defining a new agent beyond
  it returns `forbidden`. Defining an existing agent again still works.
- `workflows.get`, `workflows.list` and `workflows.put` give the workflow's `jobs`, in the shape
  that a run's jobs have before the run adds its state. A run's jobs add `if`, each job's
  condition.
- A workflow takes `run-name`, the title of each run, which may read `inputs`, `event` and `run`,
  such as `Fix ${{ event.data.issue.shortId }}`. Every run has a `title`: what `run-name` wrote
  as the run started, or the workflow's name. A run whose `run-name` writes nothing doesn't
  start.
- `workflows.secrets` says, for each secret that a workflow reads, whether it's found for the
  principal that needs it: the webhook's signing secret among the owner's secrets, and each
  `secrets.NAME` for the principal that runs act for. Values are never returned.
- A webhook whose secret isn't held logs the secret's name without the closing `}`.

## 0.1.30 (2026-12-28)

- Tool workers can run behind a URL in your app, with no connection to Wardrik. Wardrik's
  `:workers` option names each one, and `Wardrik.Workers.Endpoint` posts each `tools/list` and
  `tools/call` to its URL as one signed JSON-RPC request. The tools follow the same rules as a
  connected worker's. `Wardrik.Workers.refuse/2` answers a call that never reached the worker's
  code, and `Wardrik.Triggers.Webhook.sign/3` signs with several secrets, so that you can rotate a secret.
  `deployment.reload` lists each endpoint's tools again. Each endpoint has its own pool of up to
  1,000 connections on each node. A call that finds every connection busy waits for one, within
  the tool's timeout. An endpoint whose secret isn't sealed logs one warning for each listing. A
  call that an endpoint's URL refuses, or answers with a JSON-RPC error, goes to the next worker
  that offers the tool.
- A tool worker's URL may use plain `http` at a private or loopback address, at a host that
  ends in `.svc` or `.cluster.local`, or at a host that the new `:http_hosts` option names, such
  as `["tools.internal", "*.corp.example"]`. `Wardrik.HTTPHosts` decides, and its message for any
  other `http` URL names `http_hosts`.
- A write to an event log no longer fails with `ArgumentError` when another writer takes the same
  sequence number at the same moment. Before, about 2 in 1,000 agent creates on a three-node
  cluster returned `500`, because every create writes to the shared audit log.
- Error messages, tool descriptions and docs give examples with "such as" and causes with "because",
  for example "can't start because its saved state can't be read".
- `Wardrik.Chat.Answer` has `phrase`, what a member typed for a call that asks for a phrase.
  `Wardrik.Chat.decide/2` sends it with the approval.
- App policies: a worker can serve a policy for calls that it doesn't run, such as the calls to an
  MCP server's tools. It offers the policy as a tool whose `_meta.policy` lists the patterns of the
  calls it decides. When a policy holds a matching call for a person, the deployment calls the app
  policy with the call's arguments, and the app policy sets the message the person reads, makes
  them type a phrase, or refuses the call. An app policy can't let a call run. No agent gets the
  tool. `Wardrik.Setup` adds the new `Wardrik.Workers.Policies` middleware to every agent. See
  "App policies" in `Wardrik.Workers`.
- A worker's confirmation can make the person type a phrase: give the result `_meta.phrase` beside
  `_meta.confirmation`. The call waits on a `Wardrik.Tool.Challenge`.
- Approving a call that waits on a `Wardrik.Tool.Challenge` takes the phrase as `phrase`. If the
  phrase is missing or different, the approval returns `invalid_request` with a message that gives
  the phrase, and the call keeps waiting.
- A policy decision has a new cause, `:app`, for an app policy that asked a person about a call or
  refused it.
- Error messages introduce their examples with "such as", for example "what a call acts on, such
  as write_file(notes/*)".
- Loading an agent's worker tools and routing a worker call no longer copy every connected worker
  or ask the authorizer once for each connection. Each node keeps an index of the workers' offers,
  `Wardrik.Workers.Index`, which it updates as workers connect and go, and the authorizer decides
  once for each distinct scope. On a local three-node cluster with 10,000 connected workers of one
  token, a tool turn used 34 ms of node CPU instead of 466 ms, and the cluster ran 144 tool turns a
  second instead of 11.
  `Wardrik.Workers.offer/3` now returns once the node's index lists the offer.
- A tool worker's connection authenticates its request again before it sends each call, and at
  every 4th ping instead of every ping, so every minute at the default `:keepalive`. A worker
  whose token is revoked gets no call after the revocation: the call goes to the next worker that
  offers the tool, and the socket closes with `1008`. If no other worker offers the tool, the
  model reads that the worker's credentials no longer work. An idle worker whose token is revoked
  is closed within a minute instead of 15 seconds. A ping collects the connection's garbage only
  if the worker sent 16 KiB or more since the last collection.
  On a local three-node cluster with 10,000 idle workers, Postgres used 0.02 to 0.03 cores for
  them instead of 0.09 to 0.11. The nodes' CPU for them stayed within the measurement's noise.
- A timeline read with both `before` and `through` returns the items that both allow, so the older
  of the two items decides where the page starts. Before, `Wardrik.EventLog.Timeline.page/2`
  returned an empty page when the `through` item was newer than the `before` item, and
  `Wardrik.EventLog.Timeline.take_page/2` ignored `through`.
- `agent.ask` returns `unavailable`, which HTTP answers with `503` and `Retry-After`, when the
  agent stops before it takes the message, as when the agent's node stops and the agent moves to
  another node. Before, the request returned `500`. The agent didn't keep the message, so sending
  it again with the same ID delivers it once.
- A tool worker that answers a call with a JSON-RPC error, such as a worker that is stopping, no
  longer fails the call. Wardrik sends the call to the next worker that offers the tool, with the
  same `idempotencyKey`, and the model reads the error only if every worker refuses. A worker's
  connection also refuses, for the worker, a call for a tool that the worker no longer lists, so a
  worker that lists no tools before it stops gets no new calls.
- A message to an agent that crashes while it wakes, or before it confirms the message, returns
  `503` with `Retry-After` instead of `500`. This happened when thousands of sleeping agents woke
  at once and the store's connections were all busy. Send the message again with the same `id`.

- If the Postgres store fails a request's read because its connection pool dropped the query, the
  HTTP API now answers `503` with a `Retry-After` header and an `unavailable` error that says the
  server is busy. Before, the request answered `500` with an empty body, and the SDKs didn't retry
  it.
- If an agent can't start because the store is busy, the `503` now says so in plain words. Before,
  its message quoted the store's error and an internal module name.
- In a cluster, following a workflow run no longer misses a change that another node makes just
  after the follow starts. `Wardrik.Workflows.Engine.subscribe/2` now returns once every node lists
  the subscription, as `Wardrik.EventLog.subscribe/2` does, and the nodes list one in about 0.1 ms.
- `agent.calls` returns an empty list for a sleeping agent, and the agent stays asleep. Before,
  `agent.calls` returned `not_found` while the agent slept.
- In a cluster, a stream of an agent's events no longer misses an event that another node writes
  just after the stream starts. Before, `Wardrik.EventLog.subscribe/2` returned before the other
  nodes listed the subscription, which took them about 6 ms, so a run that ended in that time
  reached the stream only after the client timed out and reconnected. Now `subscribe/2` returns
  once every node lists the subscription, and the nodes send each other subscriptions at once
  instead of in batches, so they list one in about 0.1 ms.
- Each node now answers `agent_ask` questions only for the runs that end on that node, from the
  run events the node keeps. Before, each node's delegation process received every event of every
  agent in the cluster, message deltas included, and worked out the reply text of every completed
  run. Under load its queue grew without end, so adding nodes lowered the replies a cluster
  answered. A question an agent asks is also answered now when the asked agent's run runs out of
  time, with "It ran out of time before it answered."
- When a node stops during the run that answers an `agent_ask` question, the asked agent runs the
  question again on another node, and that run now sends the answer. Before, the answer was lost.
  When the asked agent may not send its answer, the daemon now logs a warning that says why. When
  the asking agent can't take the answer yet, as while the deployment starts, the answer is sent
  again after a wait that doubles from a second up to a minute, instead of being lost.
- An `agent_ask` question that couldn't be sent, as to an agent that doesn't exist, no longer
  leaves its record in the store. When a run that a node stopped is run again and answers, the
  first run's record is deleted too. Each question also records where the asked agent's log ended,
  so a node that starts reads each log only from the earliest waiting question, not from the start.
  Questions recorded before this release are read from the start of the log, as before.

- `Wardrik.Store.Adapter` has a new optional callback, `last/3`, that returns the greatest path
  under a prefix with no `/` after it, and `Wardrik.Store.last/3` and `Wardrik.Store.last?/1`
  call it. `Wardrik.Store.ETS` and `Wardrik.Store.Ecto` implement it, so the event log finds the
  end of a log in one read on any node, however long the log is. Before, a node that hadn't
  written the log read about two keys for each doubling of its length. `Wardrik.Store.EKV` and
  `Wardrik.Store.S3` don't implement it, because neither can read keys in order from the end, so
  the event log reads one key at a time there as before.
- The event log saves each log's activity in the store every 100 events, under the new
  `wardrik_activity` scope. A node that writes or reads a log it hasn't read before, as after an
  agent moves, a node restarts or an HTTP node writes for the first time, folds only the events
  after the saved activity. Before, that node read the whole log, which took about 900 ms for a
  log of 100,000 events on local Postgres; now it takes about 10 ms. A log that has no saved
  activity yet, as after an upgrade, is read in full once. `Wardrik.EventLog.delete/2` removes the
  saved activity with the log.
- A chat message that comes just after its room's process stops, as when the room moves to another
  node, is answered, and a workflow run carries on just after its server stops. Before, the start
  could fail while the cluster's registry still named the stopped process, so the message went
  unanswered or the run didn't carry on. Rooms, runs and agents start through
  `WardrikCore.Servers`.
- An agent stopped during a tool call no longer shows that call as running until it starts again.
  When an agent stops, its activity keeps only the calls a parked run waits on for a person, so
  pending approvals still show while it is asleep.

## 0.1.29 (2026-12-27)

- `deployment.runtime` reports a node's memory against its container's memory limit, under cgroup
  v2 or cgroup v1, where one is set. Before, a node in a container or a Kubernetes pod reported the
  whole machine's memory, so the Nodes page showed room the container didn't have. The new
  `Wardrik.Memory.read/1` reads the limit. `agents.max_memory` still measures the machine's memory,
  so set `agents.max_per_node` in a container.
- When every Postgres connection is busy, a query waits for one instead of failing after about
  100 ms. It fails only after queries have waited longer than a second throughout five seconds,
  and it has waited two seconds itself. A `Wardrik.Store.Ecto` URL can set `pool_size`,
  `queue_target` and `queue_interval`.
- An agent whose save the store fails tries the save again up to three times before it stops, so
  a busy store slows agents down instead of stopping them.
- An event the store can't keep still reaches the streams that follow its log, without a sequence
  number. A reply whose `run.completed` couldn't be kept now ends instead of waiting forever.
- A reply takes fewer store reads. A stream passes on the events that arrive in order without
  reading them back, finding the end of a log this node writes takes two reads however long it is,
  and an agent's worker tools are authorized in one call however many workers are connected. A
  chatty reply with three worker tool calls took 158 queries and now takes 89, and with 100
  workers connected it took about 1,200.
- An agent lists its owners' shared documents once a turn, not again before each step.
- The event log tries again up to three times to keep an event that the store failed to keep,
  as the new `:retries` option of `Wardrik.EventLog` says, before it logs the event as lost.
- An agent that doesn't start in time against a busy store answers the request with `503` and a
  message to try again, not `500`. Every `503` now has a `Retry-After` header of 5 seconds.
- `Wardrik.Authorizer.authorize_many/1` decides requests of several scopes in one call to the
  authorizer.
- `Wardrik.HTTP.Authenticator` has a new callback, `name_principal/2`, that names the principal of
  each call for a tool worker, as `_meta.principal`. It gets a `Wardrik.HTTP.Authenticator.Name`
  with the worker's scope and the principal's ID. `use Wardrik.HTTP.Authenticator` declares the
  behaviour and sends the ID unchanged.
- Deprecated: an authenticator that declares `@behaviour Wardrik.HTTP.Authenticator` without
  `name_principal/2` still works, and its workers get each principal's ID, but the endpoint logs a
  warning when it starts. Write `use Wardrik.HTTP.Authenticator` in place of the `@behaviour` line,
  or define `name_principal/2`. A later 0.x release makes the callback required.
- A tool worker's connection no longer copies every other worker's tools when it offers its own,
  and collects its garbage at each keepalive ping. The connection sends the time it connected in a
  `Wardrik.Server.Offer`, so a worker that lists its tools again keeps its place. On a 32-thread
  AMD Ryzen AI Max+ 395, an idle connection held about 1.9 MB at 1,000 workers and 3.1 MB at
  3,000, and 10,000 workers ran a container out of its 16 GB. Now an idle connection holds about
  10 KB, and 10,000 workers fit in a 16 GB container with the whole daemon under 1 GB.
- A `Wardrik.Server` module that defines only the deprecated `offer/2` still receives workers'
  offers. `Wardrik.HTTP.Endpoint` checks the module once when it starts, calls `offer/2` through
  `Wardrik.HTTP.OfferAdapter`, and logs a warning that names the module. Define `offer/1` before a
  later 0.x release removes the adapter.
- An agent's worker tools are chosen in time that grows with the number of offers, not with its
  square.
- Forgetting an agent deletes its event logs, the events of every one of its conversations, what it
  spent, and the questions other agents asked it and it hadn't answered. Before, the events stayed
  until retention dropped them. The audit still keeps who forgot the agent until retention drops
  it. `Wardrik.EventLog.delete/2` deletes logs, and each node in the cluster forgets what it counted
  of them.
- Deleting an agent's saved state also deletes the note that says why the state couldn't be read.

## 0.1.28 (2026-12-27)

- A trigger whose `at` has an offset, such as `2026-11-17T17:00:00Z`, runs again when the agent's
  time zone isn't UTC. Before, the trigger was saved with the agent's zone, didn't read, and never
  ran. A trigger saved that way reads again after the upgrade and runs once, late.
- A trigger that doesn't read no longer keeps its last next run, so the deployment doesn't report
  work as due when no work will run.
- Breaking: a tool worker's results are trusted by default, so they no longer label the run
  `"outside"`, and calls that the policy allows keep running without a person after a worker tool
  returns. This loosens the gate on gated calls that follow a worker's result. A worker tool
  annotated `openWorldHint: true` still labels every result `"outside"`, and a worker labels one
  result with `_meta.labels`, such as `["outside"]`. `:trusted_workers` now defaults to `true`. To
  keep labelling every worker result, set `trusted_workers: false`. With `trusted_workers: true`, a
  tool annotated `openWorldHint: true` is now labelled, where it wasn't before.
- A message to ask takes `metadata`, which the model doesn't read. A tool worker gets it with each
  call in the run that the message starts, as `_meta.metadata`.
- A tool worker can ask a person to confirm a call: it answers with `_meta.confirmation`, and the call
  waits on the same approval card as a policy's ask. If the person approves, the worker gets the call
  again with the same `idempotencyKey` and `_meta.confirmed: true`. The audit records the wait as a
  `tool_call.decided` with the cause `tool`. The policy still decides first.
- Breaking: `Wardrik.Workers.UnavailableError` is gone. A call that no connected worker offers raises
  `Wardrik.Tool.UnavailableError`, and is retried as the agent's `retries` allow, whatever the
  tool's hints, so a worker that connects again in that time runs it with the same idempotency key.
  This holds for a call approved or carried on after a restart before its worker reconnects. Code
  that rescues `Wardrik.Workers.UnavailableError` rescues `Wardrik.Tool.UnavailableError` instead.
- An MCP server that can't be reached before a call is sent raises `Wardrik.Tool.UnavailableError`,
  so the call is retried whatever the tool's hints. `Wardrik.MCP.UnavailableError` now means that
  the server failed while it ran the call, which is retried only for read-only or idempotent tools.

## 0.1.27 (2026-12-27)

- Each agent now puts itself to sleep after its `idle_timeout`, and writes its digest first. Before,
  one process put every agent to sleep, reading each agent's definition as it went idle. With tens
  of thousands of agents it fell behind, agents stayed awake, and a restart woke them all.
- The audit records each approval and denial of a waiting call as `wardrik.interrupt.decided`, with the
  person who decided and, in `assumed_by`, the app or agent that acted for them. Sinks get it too.
- Defining an agent no longer slows down as the deployment holds more agents. Before, each define
  listed every saved agent, and the trigger scheduler read every trigger one at a time each minute
  while defines waited on it. At 31,000 agents on Postgres, defines fell to 21 a second and some
  failed; they now stay above 200 a second at 100,000 agents.
- The trigger scheduler keeps one timer for each trigger. Before, each reconcile started another
  timer for every trigger without cancelling the last one.

## 0.1.26 (2026-12-26)

- Forgetting an agent deletes its files too. Before, a new agent with the same ID could read the
  files of the agent that was forgotten.

## 0.1.25 (2026-12-26)

- A trigger takes `history`, `keep` (default) or `clear`. With `clear`, each run asks the agent in a
  new conversation of its own, so the run starts with no history. A trigger with `history: clear`
  has no `ask_in`.
- `Wardrik.Credentials.Broker.list_servers/1` asks the credential broker for the MCP servers it lists.
- While a call waits on a credential broker's `authorize` link, Wardrik asks the broker again every 30
  seconds, so a broker that can't reach Wardrik doesn't need to send `granted`.

## 0.1.24 (2026-12-26)

- The rooms and pickers of a chat channel read the agents they offer in one list, not with one
  definition read for each agent.
- `policies.list`, a workspace's file list, a vault's list and a channel's installations read what they
  need at once, not key by key.
- The `agents_list` tool gives each agent's `display_name`.
- `agents.list` and `agent.read` give the `channels` an agent's definition names.

## 0.1.23 (2026-12-26)

- `agents.list`, `agent.read` and `interrupts.list` give each agent's `display_name`: its definition's, or else the
  one its `Wardrik.Resolver` gives.
- `Wardrik.Resolver` has an optional callback, `names/2`, which returns the display names of many agents
  at once. Without it, a list resolves each agent that has no `display_name`.
- `Wardrik.Authorizer` has an optional callback, `authorize_many/2`, which decides many requests at once.
  Without it, a list calls `authorize/2` for each agent.
- `agents.list`, `conversations.list`, `interrupts.list`, `events.list` and `deployment.nodes` read
  what they need for all the agents at once, so the number of reads from the store doesn't grow with
  the number of agents.

## 0.1.22 (2026-12-26)

- A chat app offers an agent without a `display_name` by the name its `Wardrik.Resolver` gives, not
  by its ID.
- `wardrik.message.completed` and `wardrik.evaluation.completed` say in `usage.cache_read` how many
  of the input tokens the provider read from its cache.
- `Wardrik.configure/2` replaces the `:prices`, `:model_options` or `:endpoints` of an instance while it
  runs. Running agents use the new values from their next turn.
- `wardrik.message.completed` names the provider of the model that answered in `provider.name`, so an
  agent whose `model` is an endpoint, or whose call moved to a fallback, shows the model it used.

## 0.1.21 (2026-12-26)

- `Wardrik.Store.Dump` copies everything a store holds to lines of text while the store is in use,
  and writes them to an empty store of any kind.
- `Wardrik.EventLog.audit/2` takes `order: :newest` and `:before`, to read the audit newest first.

## 0.1.20 (2026-12-25)

- Wardrik keeps each failure that had no plain words for an hour, in memory, by the key its message
  gave, with values that look like secrets removed. `failures.get` reads one, and the action is
  `failure.read` on the deployment. See `Wardrik.FailureStore`.

## 0.1.19 (2026-12-25)

- A server reached over HTTP no longer fails with "socket closed" after it sat idle: a connection
  idle for 10 seconds isn't reused. When a server can't connect, the error says why, such as
  "Send Failure: socket closed", instead of an unknown reason.

## 0.1.18 (2026-12-24)

- Wardrik's `:timezone` option sets the deployment's time zone, `"Etc/UTC"` unless set. An agent
  works in its definition's `timezone`, or in the deployment's.
- A trigger without a `timezone` reads its times in its agent's time zone, and a workflow's
  schedule or a budget without one reads them in the deployment's. As Wardrik starts, it moves the
  triggers that inherit a zone to the zone they now inherit.
- Each turn tells the agent today's date in its time zone, in one line of its instructions.
  `Wardrik.Today` is the middleware that adds it.
- `Wardrik.Triggers.put/4`, `Wardrik.Triggers.set/4`, `Wardrik.Triggers.Trigger.decode/2`,
  `Wardrik.Policy.decode/2` and `Wardrik.Policy.Budget.decode/2` take `:timezone`, the zone for
  what doesn't set one.

## 0.1.17 (2026-12-23)

- Running a workflow run again just after it ended no longer leaves the rerun waiting forever:
  the rerun waits for the ended run to stop first.

## 0.1.16 (2026-12-23)

- Wardrik's `:host_operations` option takes a `Wardrik.HostOperations`: your app's operations
  that a suggestion's steps can name beside Wardrik's. Each is checked before any step runs.
- Suggestions: an agent or a person suggests a way to help to an owner, and a person accepts or
  declines it through `suggestions.put`, `suggestions.list`, `suggestions.get`,
  `suggestions.accept` and `suggestions.decline`. A suggestion's steps are operations with their
  input. Accepting a suggestion authorizes every step as the person who accepts it, then runs the
  steps in order. Declining a suggestion keeps the person's note, and the same name can't be
  suggested again. Every agent with a principal gets the tool `suggest`. The `:open_suggestions`
  option limits how many open suggestions each maker has, 3 unless set.
- Errors, tool descriptions and the MCP server's instructions no longer name the product. They say
  "the deployment", since a deployment may run under a name of its own.
- `Wardrik.HTTP.MCP.serve/3` takes `:title`, the name that clients show for the server. The server
  has no title unless it's set.
- The `:oauth` option's `:client_name` is the host of `:page` unless set. Before, it was `Wardrik`.

## 0.1.15 (2026-12-22)

- A workflow's `concurrency` names a group whose runs run one at a time. A run waits as
  `:pending` while another run of its group runs, a newer run replaces the pending one, and
  `cancel-in-progress` cancels the run in progress instead. Each group has one process in the
  cluster. See `Wardrik.Workflow.Concurrency`. A run has `group`.
- A workflow step with `uses: tool/NAME`, `agent:` and `with:` has the agent call one of its tools
  itself. The step's output `result` is the tool's answer. See `Wardrik.Workflow.Call`.
- `agent.ask` takes a `call`, a tool and its arguments, for the agent to call without its model.
- `Wardrik.Policy.Middleware` asks a person before a direct call that no rule or judge allows,
  and every agent now has the middleware, so an agent without a policy asks too.
- `Wardrik.Expression.Template.evaluate/2` keeps the value of a template that is one expression.
- A timeline keeps a refused tool call as `:denied` when its `tool_call.completed` follows.
- A workflow's `on` takes `schedule`, a list of cron expressions with an optional `timezone`, and
  `webhook`, with a secret, how to verify it and an optional `when`. Each starts runs without a
  person: a scheduled run reads `{schedule: CRON}` as `event`, and a webhook run the request's JSON
  body. See `Wardrik.Workflow.Triggers`. `workflows.deliver` passes a webhook request to a workflow.
- A run that a schedule or a webhook starts acts for whoever saved the workflow last, or for the
  deployment when the workflow is in the `:workflows` option, and its start is authorized with actor
  `{:trigger, "OWNER:NAME"}`. Saved workflows record `saved_by`, and runs record their `trigger`.
  The agent steps of a webhook run label what they're asked `outside`.
- `Wardrik.Triggers.agents/1` lists the IDs that have triggers, and a webhook trigger's
  `Wardrik.Triggers.Target.Ask` carries the request's whole `body`.
- `workflow_runs.stats` says how the newest 50 ended runs of a workflow went: for the workflow,
  each job and each step, how many ran, how many succeeded, and the median and 95th-percentile
  durations. Jobs also say how often a send-back ran them again, and agent steps the tokens and
  cost they used.
- Each step of a workflow run records when it started and ended, and an agent step records the
  tokens and cost of the agent's runs as `usage`. Runs, jobs and steps record their times to the
  millisecond.
- `workflow_runs.get` streams: the run as it is, then the run again each time it changes. Over
  HTTP, read the run with `Accept: text/event-stream`.
- Each job of a workflow run, as `workflow_runs.get` gives it, has its `name`, the jobs that it
  `needs`, its `send_back` (`to` and `max_iterations`), and its `sent_back` (`from` and
  `iteration`) when a send-back ran it again.
- `Wardrik.AgentDirectory` and the `:directory` option let workflow steps name agents by the
  names their owners gave them. A step's `agent` is looked up among the run owner's agents.
  Without a directory, it is the agent's ID, as before.
- The `ops` tool group's summary names workflows, so agents with `ops/` tools find the workflow
  operations.

- Owners save workflows and run them through operations: `workflows.put`, `workflows.run`,
  `workflow_runs.get`, `workflow_runs.rerun` and the rest, which `Wardrik.Workflows` and
  `Wardrik.WorkflowRuns` call. The `:workflows` option declares the deployment's own, which no
  owner can replace. Running a job on a runner is `runner.use` on `{:runner, name}`, which your
  authorizer decides.
- `Wardrik.Workflows.Engine` runs workflows: `start/3`, `fetch/2`, `list/1`, `cancel/2`, `rerun/3`
  and `subscribe/2`. Each run has one process in the cluster, keeps each change before its next step,
  and carries on after a restart or a crash. Jobs run as soon as the jobs they need end. Steps
  read secrets from `Wardrik.Keys`, and what steps print hides them.
- A job's `send-back` runs an earlier job again, and every job after it, with `feedback` in
  `sent_back`. When the earlier job has run `max-iterations` times, the job fails instead.
- A job's `strategy` runs the job once for each combination of a matrix, with `include`,
  `exclude`, `fail-fast` and `max-parallel`. A matrix can be an expression that Wardrik reads when
  the job starts, such as `${{ fromJSON(needs.plan.outputs.tasks) }}`. Steps read the
  combination's values in `matrix`.
- An agent step with `outputs` gets them from the tool `workflow_result`, which refuses outputs
  that don't match their JSON Schemas so the agent can fix them. Every agent gets the tool while
  it answers such a step. An agent step without `outputs` gives its reply as the output `text`.
- The `:runners` option names the runners a job's `runs-on` picks, such as
  `runners: [local: {Wardrik.Runner.Local, root: "/var/lib/wardrik/runs"}]`.

## 0.1.14 (2026-12-22)

- `Wardrik.Workflow` reads a workflow written as in GitHub Actions: jobs with `needs`, `if`,
  `runs-on`, `env`, `outputs` and steps that run a script (`run:`) or ask an agent (`agent:` with
  typed `outputs`), and `send-back` to run an earlier job again. Nothing runs workflows yet.
- Expressions where a workflow gives the context `job` can call `success()`, `failure()`,
  `cancelled()` and `always()`.
- `Wardrik.Expression` reads and evaluates expressions written as in GitHub Actions, such as
  `event.action == 'completed' && contains(event.labels.*.name, 'bug')`.
  `Wardrik.Expression.Template` puts the values of `${{ }}` expressions in text.
- A webhook trigger's `when` is an expression on `event`, the request's JSON body, such as
  `"event.action == 'opened'"`. It's one expression, not a list. A `when` written as policy
  conditions, such as `"action = opened"`, is refused with the expression to write instead.
- Stored triggers and agent definitions whose `when` holds policy conditions are read with `when`
  rewritten as an expression. A value with `*` becomes `startsWith`, `endsWith` or `contains`, and
  `*` alone becomes `!= null`. A condition on a list in the body, which matched when any item
  matched, needs `contains` or a filter such as `event.labels.*.name` after the rewrite.
- `Wardrik.Runner.Local` runs workflow steps in a directory on this machine, with an empty
  environment.

## 0.1.13 (2026-12-22)

- A webhook trigger with `verify: hmac` checks the HMAC-SHA256 of the request's body, sent as
  hexadecimal in the header that `header` names, after an optional `prefix` such as `sha256=`.

## 0.1.12 (2026-12-21)

- A scope whose context has `:acts_for` starts conversations private to that person, such as a
  report for them, and reads and writes that person's private conversations.
- An agent working in a conversation private to one person reads that person's other private
  conversations with its `agents/*` and `ops/*` tools. In a shared conversation it reads only
  shared ones.
- A conversation that a person starts directly, through an app that acts for them, or by a direct
  message on a channel is private to them. Only they, and an agent that acts for them, read its
  title, messages, timeline, events and calls, send it messages or clear it. Others who may read
  the agent see that it exists, its status and its runs, and may cancel or stop it. Whoever may
  decide the agent's calls sees each waiting call in it, without the rest of the conversation.
  Conversations that a room, a trigger or another agent starts stay shared. The authorizer gets
  a conversation's `participants` in its context. Saved conversation records are upgraded by the
  same rule, with channel conversations shared.
- `show` tells the model that an input keeps what the person enters only when its value is bound
  to the data model, and its answer warns about each input whose value is fixed. It asks for
  the button that submits a form to be primary.
- A chat channel shows the surfaces that an agent shows with the tool `show` in the thread. The
  replies server delivers each surface as an `{:surface, id, messages}` post with every message
  about it, and a later delivery of the same surface carries what the first one returned in
  `:shown`, so the channel can change its message.
- `Wardrik.Chat.Replies.find_surface/2` returns the messages of a surface shown in a thread, and an
  inbound message with an `:action` sends a click on a surface to the agent.
- The chat channel option `dashboard` is the URL of the dashboard's chat page, which a channel can
  link conversations to.
- `Wardrik.Testing.Server` answers a click on a surface with `"Answered: Clicked "` followed by the
  action and the data model as JSON.
- `agent.ask` takes `context`, which the agent reads after the message while the timeline, and the
  conversation's title, show only the message. An app can say which page the person writes from
  without the page's details becoming the conversation's title.

## 0.1.11 (2026-12-20)

- The `agents/*` tools include `conversations_list`, which lists the conversations an agent may
  reach by title. It can list one agent's conversations, or the ones whose title contains some text.
- `interrupts.list` and `deployment.runtime` give the title of each conversation they name.
- `Wardrik.Testing.Server` lists the conversations that messages were sent to, titled by their
  first message, and takes the `agent`, `sender` and `query` filters of `conversations.list`.
- Wardrik keeps a record of each conversation: its title, from its first message, who sent that
  message, and when the first and latest messages arrived. `conversations.list` reads the records.
  Wardrik makes records for saved conversations when it starts, and forgetting an agent deletes
  them.
- `agents.list` lists each agent once, with a count of its conversations.
- A model call that waits for approval, for example because the agent spent its budget, no longer
  writes a `message.completed` event. The event had repeated the previous answer and given the
  ceiling's question as an error, which stayed at the end of the run in the timeline after the call
  was approved.
- Every agent gets the tool `show`, in the group `ui`, which shows a person cards, forms, buttons,
  lists and charts in the chat as A2UI 1.0 messages. It checks each message first, and a later call
  with the same surface ID changes that surface. See `Wardrik.SurfaceTools`.
- `agent.ask` takes `action`, a click on a surface the agent showed. The agent reads the A2UI
  action as JSON, with the surface's `data_model` when it asks for it, and the conversation shows
  the action's `userMessage`, or "Clicked" and its name.
- `Wardrik.new/1` takes `tool_sets`: names that stand for several `tools` entries. A definition
  that lists a set's name gets every entry in it.

## 0.1.10 (2026-12-20)

- Saving an MCP server keeps how long its calls may take, how much of a result the model gets,
  which of its tools ask a person, and what each call costs.
- A run in the timeline has a `:decision` step for each answer to a call that waited for
  approval: whether it was approved, rejected or expired, who answered, and their note or reason.

## 0.1.9 (2026-12-20)

- On a trusted MCP server, Wardrik labels the results of a tool annotated `openWorldHint: true`
  as untrusted content. Before, a trusted server's results were never labelled. A tool without the
  annotation is still trusted with its server.
- Each call that `interrupts.list` returns has `"run"`, the ID of the run that waits, `"since"`,
  when it began to wait, and `"asked"`, who sent the message the run answers.
- What an agent is doing says `"since"` when each thing began, and the ID of the `"run"` it's part
  of.
- `agent.timeline` takes `"through"`, an item ID, and returns that item and the items before it.
  With `"limit": 1`, it returns one item alone, such as a run as `run-<ID>`.
- `agent.runs` takes `"all_conversations": true` and returns the runs of all the agent's
  conversations, newest first, with the totals across them. Each run names its `"conversation"`.
- The HTTP API reads `true` and `false` in the query as booleans.
- `agent.runs` takes `"trigger"`, a trigger's name, and returns only the runs that trigger started,
  with their totals. Each run has `"triggers"`, the names of the triggers whose messages it answers.
- Each call that `agent.calls` returns has `"run"`, the ID of the run it's part of.

## 0.1.8 (2026-12-19)

- A recurring trigger skips a run while its agent is busy, unless it sets `overlap`. Before, it
  defaulted to `settle`, which cancelled a turn waiting on a person once the next run came due, so a
  question asked six hours before was lost when a six-hourly trigger fired. A waiting turn now waits
  until someone answers or `approval_timeout` passes. Set `overlap: settle` to keep the old
  behaviour. A trigger saved with `agent.trigger_set` before this release keeps `settle`.
- An agent's definition can set `approval_timeout`, which wins over the one that `Wardrik.new/1`
  sets for every agent. Set it to `infinity` for an agent whose questions should wait until someone
  answers.
- `wardrik.run.started` names the triggers that sent the messages the run answers, in
  `run.triggers`. A sink no longer has to match `message_ids` to earlier `message.created` events.
- `agent.timeline` streams. The first element is the newest page, and each one after holds the
  items that an event changed, a clear, or a piece of streamed text. A screen stays current without
  reading the conversation again after each event.
- A node takes no new agents once 85% of the machine's memory is in use, unless `max_memory` in
  `:agents` says otherwise. Memory the system can reclaim counts as free. A node above the limit
  keeps running its agents, and new agents start on the node with the most room. Set `100` to
  turn it off.
- `agent.timeline` reads a conversation back from its newest event and stops once it has the page,
  so a page takes the same time however long the conversation is. It read every kept event before.
  `Wardrik.EventLog.view_back/4` and `Wardrik.EventLog.Timeline.take_page/2` do the reading.
- An idle agent compacts its memory after 15 seconds by default. A turn leaves garbage that an idle
  agent held until its next turn, often ten times the data it keeps. To change the wait, set
  `hibernate_after` in `:agents`.
- An agent definition's `keep_reasoning` sets whether the history keeps the model's reasoning after
  each turn. By default, a finished turn's reasoning is removed.
- An agent can call an MCP server's tools in the same turn that it connects to the server with the
  server's `connect` tool. A server that is added while a turn runs is offered at the turn's next
  model call.
- `agent.timeline` takes `"limit"`, to return only the newest items, and `"before"`, an item ID, to
  return the items before that item. Its answer says in `"more"` whether older items remain.
  `Wardrik.EventLog.Timeline.page/2` returns one page of a timeline.
- Saving an agent writes only the part of its conversation that changed. `Wardrik.Store.Durable`
  keeps each list longer than 16 items in pages beside the saved state, and a save writes only
  new pages. Before, each step of a turn saved the whole conversation again, twice.
- DurableServer's discovery no longer reads every saved agent every 30 seconds. Listings name each
  saved state without reading it, so sleeping agents cost nothing until they change.
- A saved state written by this release can't be read by an earlier release.
- Waking an agent and running a turn use far less memory. Wardrik keeps its running instance in
  `:persistent_term`, so code that reads the instance no longer copies it. Before, an agent that
  woke from its saved state held about 3 MB of copies until it went idle, and 300 agents that woke
  at once took about 1 GB. They now take about 90 MB.

## 0.1.7 (2026-12-17)

- An option's secret can be `{:secret, owner, name}`, a secret that the owner holds, read each time
  it's used. A chat app reads its secrets this way.
- `Wardrik.Channels.add/2` starts a chat app while Wardrik runs, and `Wardrik.Channels.remove/2`
  stops it. The `:added_channels` option returns the chat apps to start again after a restart.
- `Wardrik.ToolCache` keeps large tool data, such as an MCP server's tools, as one copy that every
  process shares.
- An MCP server with many tools needs much less memory. Each tool held its own copy of the configuration.
- A resolver can give an agent tools of its own, with `:capabilities` in `Wardrik.Resolved`. `agent.resolved`
  lists their names.

## 0.1.6 (2026-12-17)

- Agents open large groups of tools when they need them. If an MCP server's tool definitions are
  larger than 4 KB together, they aren't sent with every model call. The agent gets the tool
  `tools_open`, which lists the groups and opens tools by name. See `Wardrik.ToolGroups`. To send every
  tool, set `tools_on_demand` to `false` in an agent's definition, or in your instance's `:defaults`.
- MCP servers no longer have the `knowledge` option, and the tool `knowledge_open` is gone. To let an
  agent use a server such as a wiki, list it in the agent's `tools`, as `wiki/*`. Remove a server
  that was saved with the option before you upgrade, and save it again without it.
- The `ops/` tools are a group too, so an agent with many of them opens the ones it needs.
- An agent can use an MCP server in the same turn that it connects to it.

## 0.1.5 (2026-12-16)

- `knowledge_open` lists a source's read-only tools, one line each, and the agent then opens only the
  tools it needs. Before, it opened all of them, so a source with many tools made each later model call
  much larger.
- `knowledge_open` connects to a source that needs a credential. Before, the agent had to call the
  server's `connect` tool first.
- A call to an MCP server that needs a credential connects again if the connection has just stopped.
  Before, the call could fail, or `connect` could say that it connected when it hadn't.
- `servers.put` takes `{"broker": {"credential": name}}` as `auth`, so a server added while Wardrik
  runs can use a credential from your broker. `Wardrik.MCPServer`'s `:auth` can be `:broker`.
- The broker's `:credentials` takes globs, as `["team-*"]`.
- A call that waits for a sign-in no longer also has a `wardrik.tool_call.completed` event that says it
  failed.

## 0.1.4 (2026-12-16)

- `servers.put` takes `trusted`. Set it to `true` if you trust what the server returns. An agent that
  reads the server's results can then still call its gated tools without approval.
- Saving a server with `trusted` set to `true` asks your authorizer for the new action
  `mcp_server.trust`, as well as `mcp_server.put`.
- Agents can share knowledge: conventions they read before every turn, and documents they search.
  Your resolver names the owners whose knowledge each agent gets, in `Wardrik.Resolved`'s
  `:knowledge`. See `Wardrik.Workspace.Knowledge`.
- An MCP server with `knowledge: true` is a knowledge source for every agent that reaches it. An agent
  opens it with the `knowledge_open` tool, and the conversation then has the server's read-only tools.
- A definition with `knowledge: false` gets neither.
- A call to a tool the agent doesn't have fails at once. Before, a policy could ask a person to
  approve the call, which then failed.

## 0.1.3 (2026-12-16)

- Requires `wardrik_core` 0.1.3.
- If an agent is too busy to confirm a message within 5 seconds, `agent.ask` returns `unavailable`,
  which is `503` over HTTP. Before, it crashed, which was a `500`.
- If you send a message again with the same ID, the agent ignores it, as the documentation says. The
  cursor in the response still leads to the first message's reply. Before, the agent answered the
  message again.
- `Wardrik.EventLog.find_message/3` returns the cursor before an agent got a message.

## 0.1.2 (2026-12-16)

- Requires `wardrik_core` and `wardrik_protocol` 0.1.2.
- A tool can answer with an image or a file's bytes. Before, the call failed, because its event
  couldn't hold them. The event now has the type of each, without its data.
- A crash in the vault, an MCP server, a notice, a trigger or a channel restarts that part alone.
  Before, some of these restarted every agent. `Wardrik.Children` describes the supervision tree.
- If the event log loses its subscribers, they restart with it. Before, idle agents stopped sleeping,
  and answers stopped reaching the agents and chats that waited for them.
- You can set model prices while Wardrik runs, with `Wardrik.Prices` or at `/v1/deployment/prices`.
  Running agents use a new price from their next turn. A model that the `:prices` option names keeps
  that price.

## 0.1.1 (2026-12-15)

- Requires `wardrik_core` and `wardrik_protocol` 0.1.1.
- If a provider rejects a prompt as too long, the history is summarised and the model is called once
  more. Before, the turn failed.
- `compaction` takes `model`, the model that writes the summaries, and `model_options`, the options
  for its calls. For example, `compaction: {model: "anthropic:claude-haiku-4-5"}` writes the
  summaries with a cheaper model than the agent's.
- Compaction is skipped while the history it would summarise is no longer than the part it keeps,
  unless the prompt fills 90% of the window. Before, an agent whose instructions and tools were
  longer than `at` wrote a summary before almost every model call.
- A run's token usage counts each summary once. Before, it counted each summary's tokens twice.
  Budgets always counted them once.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- An MCP server's `only` and `except` take globs, as `gated` does. For example,
  `except: ["delete_*"]` leaves out every tool whose name starts with `delete_`. Before, a glob in
  `except` matched no tool, so the agent was still offered the tools it was meant to leave out.
- Requires `wardrik_core` and `wardrik_protocol` 0.1.0.

## 0.1.0-rc.35 (2026-12-14)

- Triggers are armed again from the clock when the clock jumps, as after the machine slept, so a
  trigger that came due meanwhile runs as the machine wakes. "Run Wardrik" says how to turn on
  clock jumps on OTP before 28.
- `deployment.activity` says whether an agent is busy, since when, and when work is next due: a
  trigger's next run, or when an agent stops waiting for a person. A host that suspends an idle
  machine reads it to know when to suspend the machine and when to start it again.
- `Wardrik.Triggers.next_at/1` returns when the next trigger runs.
- `servers.list` answers `settings` for each server saved at runtime: what it was saved with, as
  `servers.put` takes it. The stored server record is now version 2. A record saved before keeps
  its URL, and its sign-in where the record names it in full.
- `agent.cancel` wakes a sleeping agent to cancel the turn it waits on. Before, the turn came back
  with the agent's next message, still asking the same question.
- Breaking: `servers.put`, `notify_targets.put` and `providers.put` replace `servers.add`,
  `notify_targets.add` and `providers.add`. Each adds the item, or replaces the owner's item with
  the same name, where the old operation returned a conflict. An item that Wardrik starts with
  still can't be replaced. A replaced server keeps its sign-ins while it signs in the same way.
  A replaced OAuth app keeps the accounts that people connected with it, and Wardrik forgets the
  client it registered for the old app.
- Breaking: `Wardrik.MCP.put/3` replaces `Wardrik.MCP.add/3`. It adds a server, or replaces the
  server with that name and closes its connections.
- `Wardrik.HTTP.MCP.serve/3` takes `:instructions`, what the client's model reads about the
  server and its tools.
- MCP connections try IPv6 first, then IPv4, so Wardrik reaches MCP servers at hosts that have
  only an IPv6 address. "Run Wardrik" shows how to do the same for model calls and other requests.
- The API can't change or forget an agent that its `Wardrik.Declarations` declare.
  `agent.define`, the `*_set` operations, `agent.describe` and `agent.forget` return a conflict.
  The declarations define the agent in a scope whose actor is `{:declaration, name}`, and the
  audit lists that actor in `assumed_by`. The API can still change the agent's triggers.
- `agent.definition` answers `source`. It is `config` for a declared agent, and `runtime` for an
  agent defined through the API.
- `policies.list` says which agents use each policy, in `agents`. It lists only the agents that
  the caller may read.
- An operation that takes an owner takes `"me"` for the scope's principal.
  `Wardrik.name_owner/2` names the owner in an operation's input.
- The audit lists the scope's actor in `assumed_by`, as `agent:ID`, `channel:NAME` or
  `app:TOKEN`, when one acted for the principal.
- Owners can save policies for their agents with the `policies.*` operations, at
  `/v1/owners/{owner}/policies`, or with `Wardrik.Policies`. Running agents that use a policy apply
  each saved version from their next turn.
- No owner can save a policy with the same name as a policy in Wardrik's `:policies` option.
- To give agents the saved policies, return `Wardrik.Operations.Policies.list_reached/2` as
  `:policies` from your resolver. Using another owner's policy is `policy.use`.
- **Upgrading:** an authorizer is asked about the `policy` kind: `policy.read`, `policy.put`,
  `policy.delete` and `policy.use`.
- `agent.policy_replay` runs an agent's recorded tool calls through an edited policy, and returns
  the calls whose decision would change. `Wardrik.Policy.replay/2` does the same for a list of
  `Wardrik.Policy.Record`s. The `Wardrik.DecisionLog` view reads those records from a log.
- `wardrik.tool_call.decided` records the data the policy used: the call's arguments and
  `resources`, the tool's `annotations` that are `true`, and the `labels` of content the agent had
  read. The `[:wardrik, :tool_call, :decided]` event's metadata has the tool `call` instead of
  `tool`.
- A value over 64 KiB in an event, such as a tool call's arguments or result, keeps its shape.
  Long strings are cut until the value fits, so short fields such as a path or an amount stay
  whole. Before, the whole value became its JSON text cut at 64 KiB.

## 0.1.0-rc.34 (2026-12-13)

- Clearing an agent, or waking it, starts it again when a lookup still finds it just after it
  stopped, as one deleted on another node of a cluster. Before, `agent clear` failed with an
  internal error.

## 0.1.0-rc.33 (2026-12-11)

- A `wardrik.tool_call.decided` event says what a policy decided about each tool call: its
  effect, its cause, and the rule and policy that decided it. Before, a log showed which calls a
  policy refused, but not which rule refused them, and nothing said a call was allowed.
- `wardrik.evaluation.completed` has `questions`: each question's text by the name its answer
  has. Before, the answers had only the names `q0`, `q1`.
- `wardrik.interrupt.resolved` has the `tool_call_id` of the call it held.

## 0.1.0-rc.32 (2026-12-11)

- Before a turn's first model call, compaction counts the history alone, as before rc.31. It
  counted every tool the agent holds, though a host's middleware may send only some, so an agent
  with many tools summarised its history at the start of every turn.
- A policy's `default: deny` refuses a gated tool that no rule names. Before, gating turned the
  denial into a request for approval, so a person could run a tool the policy meant to refuse.
- An agent's tools can name one worker tool, as `workers/lookup`, or several with `*`, as
  `workers/ship_*`. Before, only `workers/*` was accepted.

## 0.1.0-rc.31 (2026-12-11)

- A read of an agent's events goes past a number no event was written at, once the event after
  it is a minute old. Two writers at once could leave one, and every read stopped there: status,
  approvals and `clear` showed the agent as it was before it.
- An agent's activity forgets the tool calls of a process that stopped without ending its run,
  once the agent starts again. A parked run's interrupts stay.
- Compaction counts a catalog context window above 200,000 tokens as 200,000. Providers often
  accept less than the catalog says. A definition's `window` still sets any size.
- An MCP server's `max_result_bytes` is now the tool runner's cap, as the `:max_result_bytes`
  annotation on each of its tools. Structured results are capped too, and a long result keeps its
  start and end, not only its start.
- Operation tools, such as `agent_timeline`, and every other tool without its own limit are capped
  at 64 KiB.
- A worker's `tools/list` can give a tool `_meta.maxResultBytes`, for how much of its answer the
  model reads.
- The compaction summary call sends the agent's instructions, tools and older history
  unchanged, and asks for the summary last. Providers that cache prompts can reuse the cached
  start of the agent's last model call.
- If none of the kept messages is from a person, compaction keeps the person's latest message
  word for word after the summary.
- A summary that comes back empty leaves the history as it was.
- Compaction runs before every model call, not only when a turn starts. A turn with many tool
  calls is compacted while it runs.
- Compaction counts the tokens the last model call reported. Before the first model call, it
  also counts the instructions and the tool definitions.
- Compaction can cut the history before a model's answer, not only before a person's message.
  A conversation with one message from a person and long tool results can now be compacted.
- When the older history is too long for one summary, it is summarised in pieces. Before, that
  summary failed, and the model call ran on the whole history.
- Compaction starts at `0.5` of the context window, down from `0.6`, and keeps `0.15` of it,
  down from `0.25`.
- Requires `wardrik_core` 0.1.0-rc.20.

## 0.1.0-rc.30 (2026-12-10)

- Pause and resume an agent's triggers. A trigger with `max_failures` pauses itself after that
  many failed runs in a row. A paused webhook trigger answers 503, so the service sends again
  later.
- `wardrik.trigger.paused` and `wardrik.trigger.resumed` go to the agent's events as well as the
  audit, so a listener sees a trigger that paused itself.
- `:approval_timeout` rejects calls nobody answered in time: 72 hours by default. A rejected call
  that would wait again is refused.
- `Wardrik.Ceiling` is a behaviour for spending limits an app defines.
- `Wardrik.Workspace.read/2` reads a file from the agent's files or a shared tree it can reach.
- A tool worker can give a tool its own timeout, as `_meta.timeoutMs` in `tools/list`.
- `Wardrik.Triggers.sources/1` returns the sources triggers may poll, with nothing started, so an
  agent's triggers can be checked without a running Wardrik. `Wardrik.Triggers.decode/3` is
  private.
- Requires `wardrik_core` 0.1.0-rc.19 and `wardrik_protocol` 0.1.0-rc.21.

## 0.1.0-rc.29 (2026-12-09)

- `Wardrik.price/1`, `context_window/1`, `generate/1`, `evaluate/2` and `subagent/3`, so a host
  doesn't need `WardrikCore` for them. `Wardrik.Channels.fetch/2` is public.
- `Wardrik.record_event/3` keeps a host's own event in the agent's log, under the host's own type.
- `Wardrik.ask_handed_off/2` asks the agent an ask a `Wardrik.Triggers.Handoff` took, with the
  trigger's name and labels.
- `Wardrik.Triggers.Source.Poll` has `agent`, the ID of the agent whose trigger polls.
- Reading an agent says `crashed` when it crashed too often to be restarted on its own. Asking it
  something starts it again.
- `message.created` events carry the `trigger` that asked.
- Requires `wardrik_core` 0.1.0-rc.18 and `wardrik_protocol` 0.1.0-rc.20.

## 0.1.0-rc.28 (2026-12-09)

- An agent whose tool returned a map with an atom key made at runtime no longer becomes
  unreadable after the next release. Agents already unreadable for this reason load again.
- Requires `wardrik_core` 0.1.0-rc.17 and `durable_server` 0.1.9.

## 0.1.0-rc.27 (2026-12-07)

- `Wardrik.Triggers.Source` lets a trigger poll anything your code can check, and ask the agent
  only when the poll finds something new. Give sources in `triggers: [sources: [...]]`.
  `Wardrik.Triggers.Feed` is one.
- An agent's definition read has `last_runs`: when each trigger last ran, and how the run went.
- A reply's text is the text of the run's last assistant message that has text. Before, it was the
  text of every step joined together, so a run that wrote a note before a tool call and then
  answered `NO_REPLY` still sent a notice. Notices, delegation answers and
  `Wardrik.Agent.reply/4` all use the new text.
- Requires `wardrik_protocol` 0.1.0-rc.19.

## 0.1.0-rc.26 (2026-12-04)

- `Wardrik.Agent.instructions_set/3`, `context_set/3`, `notify_set/3` and `describe/3` change
  one part of an agent's definition and keep the rest. The agent's policy boundary doesn't
  change. Agents get them as `ops/agent.instructions_set` and so on.
- **Breaking:** the authorizer is asked for `agent.trigger_set` and `agent.trigger_remove`, not
  `agent.define`, when triggers change. Each new operation is asked for its own action, too.
- Requires `wardrik_protocol` 0.1.0-rc.18.

## 0.1.0-rc.25 (2026-12-03)

- `Wardrik.Triggers.Handoff` lets the host take what a trigger would ask its agent. Set it with
  `triggers: [handoff: {module, opts}]`. The handoff returns `:asked` when the host took the ask,
  and the agent isn't asked. It returns `:pass` to let the trigger ask the agent as before.
- `Wardrik.Triggers.Target.Ask` has two new fields. `:instructions` holds the trigger's own
  prompt. `:outside` holds what came from outside: a feed's new entries or a webhook request's
  body. `:prompt` still holds both. `Wardrik.Triggers.Feed.outside/1` and
  `Wardrik.Triggers.Webhook.outside/1` return the outside part on its own.
- An MCP tool whose name has more than 64 characters, or contains `.`, now works. The model sees
  a shortened name, and approvals, policies and events show the full name.
- Requires `wardrik_core` 0.1.0-rc.16, `durable_server` 0.1.8 and `group` 0.3.2.
- **Upgrading:** nodes on this release can't share agents, workers or event subscribers with nodes
  on an earlier release. Stop every node of a cluster, then start them all on this release.

## 0.1.0-rc.24 (2026-12-02)

- When someone replies to a notice in a chat thread, the agent that sent the notice answers. The
  reply needs no mention, and the first reply is sent with the notice quoted. A member who can't
  read that agent is answered by the room's agent.
- Each chat thread keeps the agent that answers it. `Wardrik.Chat.Rooms.start/2` takes `agent:`,
  or `notice:` for an adapter that posted a notice, and `Wardrik.Chat.Rooms.get_thread/2` returns
  a `Wardrik.Chat.Thread`. Threads kept by an earlier release are answered by the room's agent.
- A channel's `agents:` option, a `Wardrik.Chat.Agents`, chooses the agent for a room or for a
  member's direct messages. The agent it names doesn't have to list the channel, so it isn't
  offered when someone picks a room's agent.
- Failure reasons in operation errors, MCP, OAuth apps, the resolver, chat installations and S3
  are in plain words, through `Wardrik.Reason.message/1`.
- **Upgrading:** rename a channel's `direct:` option to `agents:`, and `Wardrik.Chat.Direct` to
  `Wardrik.Chat.Agents`. Its `find_agent/2` gets a `Wardrik.Chat.Agents.Request` with `room` and
  `direct?`, and returns `:default` for a room whose bound agent should answer.
  `Wardrik.Chat.Inbound` no longer has `parent_notice`.
- Requires `wardrik_core` 0.1.0-rc.15 and `wardrik_protocol` 0.1.0-rc.17.

## 0.1.0-rc.23 (2026-11-25)

- While an agent works, a chat thread shows each step of the run: each model call with the end of
  its reasoning, each tool call, and each retry. A step that runs quietly shows how long it has
  run. Set a channel's `reasoning: false` to leave the reasoning out.
- `Wardrik.Chat.rate/2` records a member's rating of a reply as `wardrik.run.rated` in the
  conversation's log, for later review and evaluations. The agent isn't told.
- A channel's `prompts` option names the prompts suggested when a member starts a conversation
  with the app, as a `Wardrik.Chat.Prompts` module. Without it, the channel suggests
  `Wardrik.Chat.Prompts.defaults/0`.
- `Wardrik.Chat.stop/3` stops the run under way in a thread, as the member who asked for it.
- A middleware can suggest questions the person might ask next with
  `Wardrik.Chat.Prompts.suggest_next/2`. Each call is recorded as `wardrik.prompts.suggested`,
  and the chat app shows the latest list with the reply.
- `Wardrik.Chat.Workspace.locate/2` returns the room and thread a conversation belongs to.
- `Wardrik.Testing.Server` lists the conversations that wait on a person.
- Chat replies' stored state is at version 4. Older state is upgraded when it's loaded.
- **Upgrading:** a chat adapter's `deliver/2` gets `{:progress, steps}` in place of
  `{:status, label}`, and may return `{:ok, id}` so the next progress post can update it.
- Requires `wardrik_protocol` 0.1.0-rc.16.

## 0.1.0-rc.22 (2026-11-25)

- A finished turn someone asked for sends no notice, since it already answered them. Finished
  notices come from turns a trigger or another agent's notice started.
- `Wardrik.Notify.Agent` takes `conversation`, the conversation it notifies the agent in.

## 0.1.0-rc.21 (2026-11-24)

- A finished turn that answers `NO_REPLY` sends no notice.
- `notify` takes a list of routes, each with its own targets and events.
- `Wardrik.Notify.Agent` tells another agent: each notice reaches it as a message, with the
  notifying conversation's labels.
- An MCP connection stops its client as it terminates.
- **Upgrading:** `Wardrik.Notify.route/1` is `routes/1`, and returns a list.
  `Wardrik.Operations.Running.awake/2` is `ensure_awake/2`.
- Requires `wardrik_protocol` 0.1.0-rc.15.

## 0.1.0-rc.20 (2026-11-19)

- A notice carries the agent's `display_name` as `name`.
- `Wardrik.Chat.Inbound` has `parent`, the text of the message a reply is under, and
  `parent_notice`, the notice payload that message carried. A reply under a notice asks with the
  message quoted and names the agent and conversation it's about.
- **Upgrading:** the `Wardrik.Chat.Direct` callback `agent/2` is `find_agent/2`.
- Requires `wardrik_protocol` 0.1.0-rc.14.

## 0.1.0-rc.19 (2026-11-19)

- A channel's `:direct` answers direct messages to the app: a `Wardrik.Chat.Direct` names the
  agent for each member, and the agent answers each message in a thread of its own, as the
  member. `Wardrik.Chat.Inbound` has `direct?`.
- A webhook trigger's `when` asks the agent only about requests that match its conditions.
- Requires `wardrik_core` 0.1.0-rc.14 and `wardrik_protocol` 0.1.0-rc.13.

## 0.1.0-rc.18 (2026-11-17)

- An MCP server's credential may be a `Wardrik.Credentials.Endpoint`. Its `url` replaces the
  server's, and its `headers` are sent with the server's own. A server whose credential always
  gives a URL may leave its own `url` out.
- `Wardrik.Credentials.Broker` takes `url`, `headers` and `expires_in` in an answer.
- A sign-in flow that ends as it is asked for its URL starts again, once.
- Requires `wardrik_core` 0.1.0-rc.13.

## 0.1.0-rc.17 (2026-11-16)

- `Wardrik.HTTP` takes `mcp: true` to serve every operation people call as an MCP tool at
  `/mcp`, for clients such as Claude Code. It's off by default. Each call runs in the request's
  scope, as its HTTP route does. See `Wardrik.HTTP.MCP`.
- `:broker` asks a service of your own for credentials, in place of the vault. Requests are
  signed both ways. See `Wardrik.Credentials.Broker`.
- A trigger an agent sets itself from a conversation answers in that conversation.
- Requires `wardrik_core` 0.1.0-rc.12 and `wardrik_protocol` 0.1.0-rc.12.
- **Upgrading:** functions are named for what they do. Callbacks: `Wardrik.Chat.installed/2` is
  `complete_install/2`, `Wardrik.Triggers.Target.fired/2` is `handle_fired/2` and
  `Wardrik.Vault.Grants.refused/2` is `report_refusal/2`. Functions: `Wardrik.started_sign_in/2`
  is `fetch_sign_in/2`; in `Wardrik.Channels`, `installed` and `owned` are `complete_install` and
  `list_installations`; `Wardrik.Chat.received` is `answer_inbound`; in `Wardrik.Chat.Rooms`,
  `joined` and `left` are `join` and `leave`; `Wardrik.Chat.Workspace.offered` is
  `list_offered_agents`; `Wardrik.Delegation.asked` is `record_ask`;
  `Wardrik.EventLog.CloudEvent.sequenced` is `put_sequence`; `touched` in
  `Wardrik.Views.Timeline` is `list_touched`; `Wardrik.MCP.Server.resolved` is `resolve_headers`;
  `Wardrik.Notify.given` is `validate_target`; `Wardrik.OAuth.started` is `fetch_sign_in`; in
  `Wardrik.OAuth.Apps`, `chosen`, `offered` and `shown` are `choose`, `list_offered` and
  `get_display_name`; `Wardrik.Workspace.File.labelled` is `label_answer`;
  `Wardrik.Workspace.Tools.failed` is `build_failure`.

## 0.1.0-rc.16 (2026-11-16)

- `Wardrik.Testing.Model` is a model for tests. It serves the Chat Completions API on a port of
  its own and answers each call from a list or a function. Point `:endpoints` at it in place of
  stubbing ReqLLM, so tests that run agents can be async.
- Requires `wardrik_core` 0.1.0-rc.11.

## 0.1.0-rc.15 (2026-11-15)

- Each judge call, by a policy or a notice judge, is recorded as `wardrik.evaluation.completed`,
  with its answers, usage and cost. A tool call's `cost` no longer includes its judge's. Read
  judge costs from the new event.
- Run totals and the timeline include judge costs.
- Requires `wardrik_core` 0.1.0-rc.10 and `wardrik_protocol` 0.1.0-rc.11.

## 0.1.0-rc.14 (2026-11-14)

- A definition's `notify.judge` asks a model whether to send each finished turn's answer. Held
  answers are recorded as `wardrik.notice.held`. Parked and failed turns are always sent, and an
  answer the model can't judge is sent. See `Wardrik.Notify`.
- `Wardrik.Notify.route/1` returns a `Wardrik.Notify.Route`.
- Requires `wardrik_core` 0.1.0-rc.9 and `wardrik_protocol` 0.1.0-rc.10.

## 0.1.0-rc.13 (2026-11-14)

- **Upgrading:** this release can't read a store an earlier one wrote. Empty it, then add a
  migration running `Wardrik.Store.Ecto.Migration` version 2 if you use `Wardrik.Store.Ecto`.
  From this release on, a release reads what earlier ones stored.
- Tools, middleware and credentials are written with `Wardrik.Tool`, `Wardrik.Capability`,
  `Wardrik.Context`, `Wardrik.Credentials` and the rest of `wardrik_core`'s modules now named
  under `Wardrik`, in place of their `WardrikCore` names.
- `:endpoints` names models called at their own `base_url`. A definition's `model` may name one.
  See `WardrikCore.start_agent/2`.
- A store keeps every value as JSON, `{"version": n, "value": ...}`, in the `Wardrik.Format`
  its scope names with `Wardrik.Store.scope/3`'s `:format`, `Wardrik.Store.Format.JSON` unless
  given. A format's `load/2` reads each version it wrote before, so a release reads what an
  earlier one kept. A read the format refuses raises `Wardrik.Store.UnreadableError`, and a write
  that isn't JSON raises `ArgumentError`.
- `Wardrik.Store.Adapter` callbacks take and return JSON text. `Wardrik.Store.Ecto.Migration`
  version 2 makes the value column `jsonb`. S3 objects are JSON.
- Vault values, workspace files, the MCP servers added at runtime and what `Wardrik.Owned` holds
  are stored in JSON formats of their own. `Wardrik.Owned` takes a kind as a module, which names
  the kind and is its records' format. `Wardrik.Vault.Sealed` has no `:version`; the store keeps
  it.
- `Wardrik.Store.Durable` keeps agents as JSON. A DurableServer kept beside them returns JSON from
  its `dump_state/1`. An agent that loads by itself is configured from its definition.
- `Wardrik.Policy.Ask` is kept as `policy_ask`. The format behaviour is `Wardrik.Format`.
- From this release, a release reads everything an earlier one stored, and is tested against a
  corpus of what each stored.
- A sign-in that finishes while connections are listed shows as connected, not ended.

## 0.1.0-rc.12 (2026-11-13)

- **Upgrading:** defining an agent asks your authorizer `mcp_server.use` and `notify_target.use`
  for each server and notify target its resolver gives it that the agent's principal doesn't
  keep, including those Wardrik starts with, owned by `deployment`. Allow them where your agents
  may use them, as `resource: {_kind, "deployment"}`, or definitions are refused.
- `notify_targets.list`, `notify_targets.add` and `notify_targets.remove` keep an owner's
  webhooks for notices, at `/v1/owners/{owner}/notify_targets`, as `Wardrik.NotifyTargets`,
  sent by `Wardrik.Notify.OwnedWebhook`. Defining an agent checks `notify_target.use` for each
  target the resolver gives it that another owner keeps.
- `connections.list`, `connections.connect` and `connections.disconnect` let a principal see,
  start and forget their own sign-ins, at `/v1/connections`, as `Wardrik.Connections`, offering
  each OAuth app they may use. Authorized on `{:connection, principal_id}`.
- `servers.list`, `servers.add` and `servers.remove` keep an owner's MCP servers, at
  `/v1/owners/{owner}/servers`, as `Wardrik.Servers`. Each runs as its reference, as
  `acme:crm`. Defining an agent checks `mcp_server.use` for each server the resolver gives it
  that another owner keeps, and refuses it where the authorizer does. `agent.resolved` names each
  server and its owner, and a server that's down is logged the same way.
- `providers.list`, `providers.add` and `providers.remove` keep an owner's OAuth apps, at
  `/v1/owners/{owner}/providers`, as `Wardrik.Providers`. `Wardrik.OAuth.Apps` is Wardrik's own
  `Wardrik.OAuth.Resolver`, used unless `:oauth` names another, and `:oauth`'s `:providers` are
  the deployment's apps. A sign-in names one app by its reference, as `acme:linear`; another
  owner's is used only where the authorizer allows `provider.use`. `Wardrik.Owned` keeps what
  owners hold.
- `Wardrik.signing_in?/3` answers `false` without `:oauth`.
- `secrets.list`, `secrets.put` and `secrets.delete` seal an owner's secrets in Wardrik's vault,
  at `/v1/owners/{owner}/secrets`, as `Wardrik.Secrets`. The owner is a name your app gives,
  never read: your authorizer decides on `{:secret, owner}`. Without `:vault_keys` they answer
  `not_supported`.
- `search_memory`, with the `files` tool, finds the files that best answer a question in plain
  words, best first, each with its best passage: BM25 over passages, with a small boost for newer
  files. `agent.memory_search` and `Wardrik.Agent.memory_search/3` search an agent's own files
  the same way. See `Wardrik.Workspace.Search`.
- `Wardrik.started_sign_in/2` returns the browser sign-in a callback's `state` belongs to, whoever
  started it.
- `agents.list` and `agent.read` give each agent's `description` and `model`.
- `agent.define` names every problem with a definition in one `invalid_request`, and refuses a
  model whose provider isn't known. A model the catalog doesn't list is still taken.
- `events.list` and `agent.events` take `order: "newest"`, with `before`, to read the latest
  events first and page back. `Wardrik.EventLog.page/3` takes `:order` and `:before`.
- A trigger with `at` runs once, at a time in its `timezone` or with an offset, then it's removed
  from the agent. It queues behind a busy turn by default. `agent.trigger_set` refuses a time
  that has passed, and answers with the trigger's next run as `next_at`. Agents set one with
  `self_schedule` or `agent_schedule`.
- `self_schedule` and `agent_schedule` schedule a message once or every so often, with a name
  made up if none is given. `self_trigger_set` and `agent_trigger_set` take a trigger's keys as
  their own arguments, from the protocol's schema, in place of `fields`.
- `Wardrik.Triggers.Target.Fired` has `last`, `true` after an `at` trigger runs.
- A saved state this release can't read is never replaced quietly. The agent's status is
  `unreadable` with the reason, such as the modules it names that the release doesn't have, and
  messages to it return a `conflict` error. `agent.define` starts it over and answers `reset`.
  `Wardrik.Store.Durable` warns once for each such state, not each discovery round.
- In development, a module a saved state names is loaded before the state is called unreadable.

## 0.1.0-rc.11 (2026-11-12)

- Requires `wardrik_core` 0.1.0-rc.6 and `wardrik_protocol` 0.1.0-rc.7.
- Takes in `wardrik_store`, `wardrik_events`, `wardrik_policy`, `wardrik_vault`, `wardrik_oauth`,
  `wardrik_mcp`, `wardrik_triggers`, `wardrik_workspace`, `wardrik_http`, `wardrik_channel` and
  `wardrik_testing`. Their modules are renamed: `WardrikStore` is `Wardrik.Store`, and the same
  for `Policy`, `Vault`, `OAuth`, `MCP`, `Triggers` and `Workspace`. `WardrikEvents` is
  `Wardrik.EventLog`, `WardrikChannel` is `Wardrik.Chat`, `WardrikHTTP` is
  `Wardrik.HTTP.Endpoint`, and `WardrikTesting` is `Wardrik.Testing`. Telemetry events and
  stored data are unchanged.
- `Wardrik.Workspaces` is `Wardrik.Workspace.Agents`.
- One `Wardrik.Sink` and one `Wardrik.Listener`, both given `%Wardrik.Event{}`. The event log's
  own `Sink` and `Listener` are gone.
- Exceptions end in `Error`: `Wardrik.MCP.UnavailableError`, `Wardrik.Workers.UnavailableError`
  and `Wardrik.Workers.LostError`.

## 0.1.0-rc.10 (2026-11-11)

- Requires `wardrik_core` 0.1.0-rc.6 and `wardrik_protocol` 0.1.0-rc.7.
- An agent with the `files` tool writes a digest of each conversation to
  `digests/<conversation>.md` before it sleeps, with its own model. `digest: false` turns it off.
  It counts towards the agent's budget, and keeps the labels of what it read. See
  `Wardrik.Digest`.
- `ops/ID` names a read too, as `ops/agent.runs`, so an agent gets only the reads it needs. Each
  tool goes into every model call.
- `agents_list` marks an agent a file declares with `"file": true`, and `agent_define` says that
  a person changes it by editing its file.
- `agent.files`, `agent.file`, `agent.file_put` and `agent.file_delete` let people and apps
  manage an agent's files, such as skills, runbooks and `MEMORY.md`. Files written this way carry
  no labels. Roles grant them as the verbs `files`, `file_put` and `file_delete`. They're never
  `ops/*` tools: agents use workspace mounts.
- `ops/read` in an agent's `tools` gives it every operation that only reads: runs, the timeline,
  running calls, what it gets from its owner, approvals waiting, the audit, nodes and resource
  use. `ops/ID`, such as `ops/agent.stop`, gives one operation that changes something; it asks
  a person unless the policy allows it. Approving and denying calls are never tools. See
  `Wardrik.OperationTools`.

## 0.1.0-rc.9 (2026-11-11)

- Requires `wardrik_core` 0.1.0-rc.5 and `wardrik_protocol` 0.1.0-rc.6.
- `deployment.runtime` returns resource use for each node and the running agents that use the
  most memory. `agent.runtime` returns one running agent's memory, mailbox size, process count and
  reductions. An agent's figures include its current turn and its running tool calls. Each
  node also reports the memory the OS gives it (on Linux), persistent-term memory, and its
  processes grouped by the module that runs them. `deployment.nodes` counts the running, idle and
  parked agents.
- `agent.resolved` returns what the resolver gives an agent: who it works for, its policies, MCP
  servers and the tools each offers now, notify targets, channels and workspaces. Notify targets
  your app delivers itself are listed by name only.

## 0.1.0-rc.8 (2026-11-06)

- Requires `wardrik_protocol` 0.1.0-rc.5, `wardrik_events` 0.1.0-rc.6, `wardrik_policy`
  0.1.0-rc.3 and `wardrik_channel` 0.1.0-rc.5.
- A notice's calls take their arguments from the interrupt. `Wardrik.Notify` no longer follows `tool_call.started`.

## 0.1.0-rc.7 (2026-11-05)

- `:agents` spreads agents across nodes: each new agent, and each agent a lost node ran, starts on
  the node with the most room under `max_per_node`, `max_memory` and `max_cpu`. Idle agents
  compact their memory after `hibernate_after` seconds.
- Locks wardrik_core, wardrik_protocol, wardrik_store, wardrik_events, wardrik_triggers and
  wardrik_channel at their latest, and ecto 3.14.3 for EEF-CVE-2026-118391.
- Defining an agent another node is starting at the same moment takes the one that node started.
  It failed with `didn't start: {:already_started, pid}`.

## 0.1.0-rc.6 (2026-11-04)

### Breaking

- `:pool` is gone. Model calls use `ReqLLM`'s own connection pool, sized by
  `config :req_llm, stream_pool_size:`.

## 0.1.0-rc.5 (2026-11-04)

- Fixes every streamed turn failing with `unknown options [:finch_name]`. Wardrik no longer passes
  `finch_name`, which `ReqLLM` refuses when it builds a stream.
- `:pool` serves model calls that don't stream. Turns stream through `ReqLLM`'s own pool, sized by
  `config :req_llm, stream_pool_size:`.

## 0.1.0-rc.4 (2026-11-04)

- Triggers with `overlap: settle`, the default except for webhooks, cancel a turn waiting on an
  unanswered interrupt, then send their prompt. The cancel is recorded as `agent.cancelled` with
  the trigger's name.
- `:model_options` sets `ReqLLM` options for every agent's model calls. A definition's
  `model_options` are merged over them and take only `temperature`, `top_p`, `max_tokens`,
  `reasoning_effort` and the call's timeouts.
- Each Wardrik starts its own `Finch` pool for model calls, set by `:pool`: 64 HTTP/1 connections
  per provider host by default, up from `ReqLLM`'s 8.
- Requires `wardrik_core`, `wardrik_protocol` and `wardrik_triggers` 0.1.0-rc.4.

## 0.1.0-rc.3 (2026-11-03)

- A model call waits up to five minutes for an answer, and as long on a stream gone quiet, so a
  model that thinks for minutes isn't cut off; your app no longer sets req_llm's timeouts.
- `sinks:` sends every kept event, agents' and the audit's, to each `Wardrik.Sink`: to ship events
  to a warehouse, a queue or tracing.
- Each node tells of the agents it runs, from a sink. Nodes that share a store without being
  clustered, as the old and new releases of a blue-green deploy do, start beside each other. A
  notice is sent at most once: one whose node stops first is lost, though the agent's interrupts
  still list what waits.
- `agents.list` reads what every agent shares in one pass, not once per agent: 10,000 agents on
  Postgres list in about 0.2s, down from 5.7s. `interrupts.list` takes about 0.05s, down from 1.6s.
- `agents.list` takes `limit` and `after`, and answers `next`. Without `limit`, it lists every
  agent.
- `Wardrik.Views.Timeline` and `Wardrik.Views.Runs` fold an agent's events, as `Wardrik.Event`s or
  JSON, into its conversation and its runs, and keep them current as events arrive.
- `agent.timeline` gives each task handed to a delegate a `subagent` step, with what it
  answered; what the delegate says and does no longer reads as the agent's answer.

### Breaking

- `events.list` and `events.head` read only the agents named: `agents` is required. Reading every
  agent's log from a cursor is gone; use a sink.
- `Wardrik.Listener` takes `:agents`, required. To take every agent's events, use a sink.

## 0.1.0-rc.2 (2026-11-02)

- `Wardrik.Resolver` says what each agent gets, as a `Wardrik.Resolved`: who it works for, its
  policy, defaults, middleware, MCP servers, notify targets, channel workspaces and shared
  workspaces. An agent reaches only what it's given.
- `Wardrik.refresh/2` applies what awake agents now resolve to, for every agent or `agents:`.
- `Wardrik.schema/0` returns `Wardrik.start_link/1`'s options as a NimbleOptions schema.
- `:credentials`, `:key_source` and `:grants` options say where credentials, API keys and OAuth
  grants come from.
- A resolver can give an agent a notify target of its own, as `{module, opts}`. Each target's
  options are checked against `c:Wardrik.Notify.schema/0`.
- `Wardrik.Channels.owned/2` lists a channel's installations for an owner your app names.
- `agents_list` gives each agent's `description`.
- `Wardrik.mcp/1` takes the instance's name or struct.
- MCP servers' header secrets are `{:secret, name}`, read as each connection starts.
- A vault secret is read only for its kind, as `:header` or `:signing_secret`.
- `sign_in/3`, `signing_in?/3` and `forget_client/2` start and follow sign-ins from your app.
- A reply's interrupts name their `agent` and `conversation`. Pass one to `approve/2` or `deny/2`
  as `interrupt:`.

### Breaking

- `:keys` is `:vault_keys`, so it isn't mistaken for `:key_source`.
- A `:key_source` returns `{:error, :not_found}` for no key, not `:error`.
- A `WardrikOAuth.Resolver` builds each provider with its `:key`:
  `WardrikOAuth.Provider.new("github", key: "github", ...)`.
- `Wardrik.Agent.decide/2` takes one keyword list: `agent:`, `decisions:` and `conversation:`.
- `:authorizer` and `:resolver` are required.
- `c:Wardrik.Authorizer.authorize/2` takes a `Wardrik.Authorizer.Request`. Resources are
  `{:agent, id}` and `{:deployment, name}`. The request names the `actor` beside the principal.
- `c:Wardrik.Resolver.resolve/2` takes a `Wardrik.Resolver.Request`.
- `Wardrik.as/3` takes `:actor` and `:context`. Agent tools and agents' answers act for the
  agent's resolved principal, with `actor: {:agent, id}`.
- Wardrik keeps no permissions, pooled budgets, API keys or secrets of its own. Your authorizer,
  resolver, `:credentials` and `:key_source` provide them.
- Agent IDs are your app's opaque text. Wardrik never parses them, and agents have no `name`.
- Conversations are a field, not part of the ID. Events carry `agent` and `conversation`, and
  `Wardrik.cursor/1` takes `%{{agent, conversation} => sequence}`.
- Operations on one agent take `conversation:` in their options:
  `Wardrik.Agent.ask(scope, "agt_1", "Hi", conversation: "C1")`. Operations with two or more path
  parameters take one keyword list:
  `Wardrik.Agent.approve(scope, agent: "agt_1", interrupt: "call_1", conversation: "C1")`.
- `agents:` filters and a listener's `:agents` take exact agent IDs, each with its conversations.
- A definition's `workspace.shared` mounts other agents' workspaces by agent ID, as the resolver
  shares them. An agent's own tree is `agents/<URL-encoded id>`.
- `Wardrik.Notify.Room` posts in the workspace the resolver gives for its channel, or skips.
- A trigger's `${NAME}` secret is the agent's resolved principal's.
- `:oauth` requires `:resolver`, a `WardrikOAuth.Resolver`.
- `finish_sign_in/3` takes `as:`. `sign_in_pages/2` and `Wardrik.HTTP`'s `:principal` say who is
  at the browser. Without them, no sign-in finishes.
- `Wardrik.start_link/1` raises `NimbleOptions.ValidationError` on a bad option.
- A worker's call `meta` gives `"agent"` as the agent's ID, not `%{"key" => id}`.
- `Wardrik.Channels` functions take keyword lists: `:channel`, then `:owner` and `:query`, or
  `:workspace`.
- `Wardrik.Delegation.asked/2` takes `:asker`, `:agent` and `:message`.
- A channel's `request/2` and `notify/2` take the request first.

### Upgrading from rc.1

Wardrik no longer knows about users, orgs, owners, tokens or secrets. Your app does, and Wardrik
asks it through modules you pass in.

Required now:

| Option | Behaviour | What it answers | In `wardrik_daemon` |
| --- | --- | --- | --- |
| `authorizer:` | `Wardrik.Authorizer` | May this request run? | `WardrikDaemon.Authorizer` |
| `resolver:` | `Wardrik.Resolver` | What does this agent get? | `WardrikDaemon.Resolver` |
| `oauth: [resolver: ...]` | `WardrikOAuth.Resolver` | Which OAuth app does this user sign in with? | `WardrikDaemon.OAuthApps` |
| `identities:` (each channel) | `WardrikChannel.Identities` | Who is this chat member? | `WardrikDaemon.ChannelMembers` |
| `Wardrik.HTTP`'s `authenticator:` | `WardrikHTTP.Authenticator` | Who sent this request? | `WardrikDaemon.Authenticator` |

Optional:

| Option | Behaviour | Default | In `wardrik_daemon` |
| --- | --- | --- | --- |
| `key_source:` | `WardrikCore.Keys` | none; ReqLLM reads its config and env | `WardrikDaemon.Keys` |
| `credentials:` | `WardrikCore.Credentials` | Wardrik's vault, with `:vault_keys` | the default |

Moved to your app (the daemon's versions in brackets):

- Tokens and grants: `Wardrik.Statement`, `grant/2`, `tokens.*` (`WardrikDaemon.Tokens`,
  `/v1/tokens`).
- Orgs, settings and ceilings: `Wardrik.Orgs`, `Wardrik.OrgSettings`, `Wardrik.Ceiling`
  (`WardrikDaemon.Orgs`, `WardrikDaemon.Ceiling`).
- Secrets and API keys: `put_secret/2` and friends, `secrets.*`, `Wardrik.Keys`
  (`WardrikDaemon.Secrets`, `WardrikDaemon.Keys`, `/v1/owners/{owner}/secrets`).
- OAuth apps and connected accounts: `providers.*`, `connections.*`
  (`WardrikDaemon.OAuthApps`, `WardrikDaemon.Connections`, `/v1/connections`).
- MCP servers and notify targets people add: `mcp_servers.*`, `notify_targets.*`
  (`WardrikDaemon.Servers`, `WardrikDaemon.NotifyTargets`).
- Agent names and owners: `Wardrik.AgentID`. Agent IDs are opaque. The daemon mints `agt_` IDs
  and keeps names in `WardrikDaemon.AgentRecords`.

Call sites:

- Conversations are an option, not an ID suffix:
  `Wardrik.Agent.ask(scope, "agt_1", "Hi", conversation: "C1")`.
- Two IDs go in one keyword list:
  `Wardrik.Agent.approve(scope, agent: "agt_1", interrupt: "call_1", conversation: "C1")`.
  So does `decide/2`: `Wardrik.Agent.decide(scope, agent: "agt_1", decisions: decisions)`.
- `keys:` is `vault_keys:`.
- `WardrikCore.Keys` returns `{:error, :not_found}` where it returned `:error`.
- Pass `key:` to `WardrikOAuth.Provider.new/2`, not `%{provider | key: key}`.
- Start a sign-in with `Wardrik.sign_in/3`, not `WardrikOAuth.authorize/3`.
- `Wardrik.as(instance, principal, actor: ..., context: ...)` replaces statements.
- Behaviour callbacks take one request struct, then options.
- A tool worker reads the calling agent's ID as `_meta.agent`, a string.

## 0.1.0-rc.1 (2026-10-30)

- `use Wardrik`: one module in your supervision tree that runs agents, keeps them in a
  `WardrikStore`, and holds them to a deployment-wide policy.
- Agents defined as data: model, instructions, tools, policy and triggers. Ask them, stream their
  answers, or wait for a `Wardrik.Reply`.
- Policies held at once by the deployment and each agent: rules that allow, ask or deny, budgets
  per agent, and ceilings per org.
- Approvals, for the people you choose to decide the calls agents wait on.
- Scopes that act as a person, with grants, roles, API tokens and your own authorizer.
- MCP servers Wardrik starts with, and servers an org or person adds as it runs. Credentials sealed
  at rest, and sign-ins that give agents people's accounts.
- Every operation as a function that takes and answers structs. Events and an audit to follow into
  your app.
- Guides for each, and Livebook notebooks that show them in action.
