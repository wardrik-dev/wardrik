# Changelog

## Unreleased

## 0.1.58 (2027-01-01)

- `secret_request` also answers the `secret` that it asks for, with its name, purpose and owner, so the
  dashboard's chat shows a form where the person saves the value. The page and the command stay in the
  answer for people who write from a chat app or a terminal.
- The tool `suggest` tells agents to use `agents.create` for a new agent. Before, its description named
  only `agent.define`, which changes an agent that exists, so accepting the suggestion was refused.
- A store on disk gives back the space that deleted data leaves in its files. Every five minutes, each
  node shrinks the files where more than a quarter, and more than 16 MB, is free. Before, the files never
  shrank, so a small disk could fill up with free space.
- On the dashboard, an agent's lists and the audit move between pages of 100 entries, the Nodes page shows
  small disks, and a click anywhere on a panel's title opens the panel. See wardrik_web 0.1.37.

## 0.1.57 (2026-12-30)

- A tool call that finished before a crash doesn't run again, and doesn't wait for a person to say whether
  it may run again. Its `tool_call.completed` event has `"replayed": true`.
- If the daemon stops while an agent runs a call that a person approved, `wardrik approval ls` lists the
  call after the restart and says that the call may have run. Before, a crash left the call waiting, and
  no list showed it.
- With Postgres, the daemon finds the agents to start again, such as those of a node that died, in a time
  that depends on how many agents are awake. Before, the daemon listed every saved agent every 30 seconds.
  The daemon builds a database index for this in the background when it starts. See wardrik 0.1.40.

## 0.1.56 (2026-12-30)

- Breaking: What a person says in a private conversation, such as a direct message, stays out of the
  agent's conversations with other people. Before, the agent's digest of a private conversation was a
  file that all its conversations could search. Digests are now under `digests/shared/` and
  `digests/private/` in the agent's file tools, and `wardrik agent files` doesn't list them. The daemon
  moves the digests when it starts. If your instructions or scripts read a digest by its path, see
  [Upgrade and back up](https://docs.wardrik.tech/run/upgrade-and-back-up/#to-0156-digests-of-private-conversations-stay-private).
- When a person mentions their own agent in a channel, or their agent runs on a schedule, the agent no
  longer reads the person's private conversations. Before, its answer in the channel could show them to
  everyone there. To have the agent use something from a private conversation, ask the agent there to
  save it to a file.
- `wardrik agent clear` also deletes the conversation's digest.
- `wardrik person erase` also deletes the digests of the person's private conversations on other people's
  agents, and `wardrik person export` includes them. When the daemon starts, it deletes the digests that
  erasures by earlier releases left behind.
- For a shared conversation that `wardrik person erase` leaves, the answer also says that its events stay
  until the retention period ends.
- The hourly deletion of old events checks up to 500 agents' and conversations' logs in each read, and
  the daemon starts faster with many conversations. See wardrik 0.1.39.

## 0.1.55 (2026-12-29)

- The dashboard's page of an agent covers all of the agent's conversations, such as those that a webhook
  trigger starts, and its Events tab shows the newest events. See wardrik_web 0.1.36.

## 0.1.54 (2026-12-29)

- A notify target that an org or a user saves can be a room in a channel:
  `wardrik notify save NAME --channel telegram --room 123456789`. The HTTP API, the dashboard and the
  `notify_target_save` tool take the same `channel` and `room`.
- An agent made `from` another keeps its own triggers and notify targets when the original is defined
  again. Before, a change to the original, or to the deployment's model settings, removed the reminders
  and the schedules that a person had set with their own assistant.

## 0.1.53 (2026-12-29)

- Runs on wardrik 0.1.36, wardrik_core 0.1.19 and wardrik_protocol 0.1.28, which change only the Elixir
  packages' documentation and add modules for trying `wardrik` in an Elixir app. The server behaves the same.

## 0.1.52 (2026-12-29)

- `member_groups` on a chat channel puts every member that the channel maps to a user in those groups, so one
  binding, such as one on `group:team`, gives them all a role. See
  [channels](https://wardrik.dev/reference/config/#channels).

## 0.1.51 (2026-12-28)

- Agents answer in Telegram. Add a channel with `type: telegram` and a bot's token, and talk to an
  agent in a private chat or a group. See [Telegram](https://docs.wardrik.tech/build/telegram/).
- `wardrik doctor` warns when a chat channel maps a member to a user who has no role. That member
  reaches only agents that they own.

## 0.1.50 (2026-12-28)

- The 64 MB limit on each of the disk store's logs, new in 0.1.48, also holds when two checkpoints of
  a log meet. Before, the store skipped the log then, and tried again half a second later. See
  wardrik 0.1.34.

## 0.1.49 (2026-12-28)

- When a node has more work than `max_per_provider` allows, messages wait their turn. Before,
  thousands of waiting model calls slowed the model gateway down, and new messages failed after 5
  seconds. See wardrik_gateway 0.1.4.

## 0.1.48 (2026-12-28)

- `wardrik doctor` and the dashboard's checks say how much room is left on the disk that holds the
  disk store. They warn when 80% of the disk is in use, and fail when 95% is.
- `services` in `config.yaml` names HTTP services that answer tools for every agent. `services.web_search`
  answers `web_search`, so agents can search with any provider. People can also save `services` on the
  dashboard's Settings page, with `wardrik config save` or over HTTP. See
  [services](https://wardrik.dev/reference/config/#services).
- `wardrik doctor` and the dashboard's checks accept an agent whose `model` names one of
  `models.endpoints` in `config.yaml`. Before, they said that the name isn't a model or an endpoint,
  although the agent ran.
- With `storage: {s3: ...}`, forgetting an agent and removing old events send far fewer requests, and an
  agent's state is saved faster. See wardrik 0.1.33.
- A daemon that keeps its state on disk limits its write-ahead logs. Before, a node that was busy all the
  time could fill its disk. See wardrik 0.1.33.

## 0.1.47 (2026-12-28)

- The dashboard's pages that group items show the groups as sections of one card, and a person can
  fold each section. The settings, Knowledge, Policies, Workflows, Operations and Nodes pages work
  this way. See wardrik_web 0.1.32.
- The dashboard's Workflows page lists every workflow in one table, and each workflow opens on a page
  of its own with its jobs, its runs and its file. See wardrik_web 0.1.32.

## 0.1.46 (2026-12-28)

- The `coding` policy that `wardrik init` writes lets a worker send Claude Code a task without asking a
  person. Claude Code's edits and commands still ask. `wardrik init` doesn't change a
  `policies/coding.yaml` that you already have. To get the same behavior, add `allow: [claude]` to it.
- A daemon that keeps its state in Postgres does less work there for each reply. It prepares each
  statement once for each connection, saves an agent in one statement and one commit, and deletes
  expired events up to 1,000 at a time. On three nodes with 512 messages at once, Postgres used about
  half the CPU for each reply. See wardrik 0.1.32.

## 0.1.45 (2026-12-28)

- The dashboard's Workflows page opens while a host still runs the previous release of the daemon,
  such as during an upgrade. See wardrik_web 0.1.31.
- The files beside an agent's page and on the dashboard's Knowledge page list AGENTS.md first, then
  the other files, the most recently written first. See wardrik_web 0.1.31.

## 0.1.44 (2026-12-28)

- `config.yaml`'s `agents: {max: n}` limits how many agents the deployment can define. Making an
  agent beyond it returns `403`, and an agent file beyond it is listed as a reload problem. The
  dashboard's settings can save it too.
- The dashboard's Workflows page shows each webhook's URL at the daemon's `base_url`.
- Agents with the operations tools can call `workflows.secrets`.
- On a cluster that keeps its store on disk, a node that starts an agent right after another node
  saved it reads that last save, with its whole conversation. Before, the node could read an older
  save, or miss pages of a long conversation and start the agent over. See wardrik 0.1.31.
- `workflows.get`, `workflows.list` and `workflows.put` return a workflow's `jobs`, and each job of
  a run has `if`. A workflow's `run-name` sets the `title` of each run, such as
  `Fix ${{ event.data.issue.shortId }}`. A run whose `run-name` writes nothing doesn't start. See
  wardrik 0.1.31.
- `GET /v1/owners/{owner}/workflows/{name}/secrets` says, for each secret that a workflow reads,
  whether the secret is found for the principal that needs it. The answer never holds a secret's
  value. See wardrik 0.1.31.
- The dashboard's Workflows, Policies, Knowledge and settings pages list every owner's items in
  sections, and a new item has a "Save for" menu that chooses its owner. See wardrik_web 0.1.30.
- The dashboard's Workflows page draws a workflow's jobs as a graph before any run. The graph
  scrolls and zooms. A workflow's summary says who owns the workflow, whom its runs act for, and
  whether each secret that it reads is found. A run opens on a page of its own, titled with the
  run's title. See wardrik_web 0.1.30.

## 0.1.43 (2026-12-28)

- `config.yaml`'s `workers` declares tool workers that an app serves at a URL. The daemon signs
  each request with the vault secrets that `secret` names, and the worker serves the agents that a
  token with its `subject` may serve. The subject is the app of the deployment's org unless set.
  `wardrik reload` lists each worker's tools again, and `wardrik doctor` lists them.
- A worker's `url` may use plain `http` at a private or loopback address, at a host that ends in
  `.svc` or `.cluster.local`, or at a host that the new top-level `http_hosts` names, such
  as `http_hosts: [tools.internal, "*.corp.example"]`. The daemon refuses any other `http` URL,
  and its message names `http_hosts`.
- CLI help and errors, `config.yaml` errors, HTTP API descriptions and the assistant's prompt give
  examples with "such as", for example "The token needs a --subject. Give one, such as --subject
  user:acme/@ana."
- `wardrik approval approve` takes `--phrase` for a call that asks the person to type a phrase.
  At a terminal, `wardrik approval` and `wardrik agent follow` ask for the phrase after you approve
  such a call, and "Decide with:" gives the phrase in the command.
- Command help, error messages and the installer state each fact on its own, without a trailing
  comparison. For example, a password that starts with `wdk_` is refused "because tokens start with it".
- The daemon's schedulers sleep as soon as they run out of work instead of spinning first, so an
  idle node uses less CPU. Three nodes with 10,000 connected tool workers used 0.22 cores instead
  of 0.66. To spin again, start the daemon with
  `ERL_FLAGS="+sbwt medium +sbwtdcpu short +sbwtdio short"`.
- `wardrik dump` on a cluster that keeps its store on disk says that every write needs a majority
  of the nodes, instead of saying that each node keeps part of the store. Each node keeps a full
  copy.
- Commands on an agent, such as `wardrik agent move`, take the agent's `agt_` ID as well as its
  name. Before, a command given an ID answered that there was no agent of that name.
- The HTTP API's port queues up to 4096 connections that aren't accepted yet, instead of 1024. On
  a node with 2 CPUs, 4,096 streams to sleeping agents at the same moment overflowed the shorter
  queue 2,276 to 5,352 times a run, and one run had 433 connections reset. With the longer queue,
  the same runs overflowed it 0 times and reset no connections. The operating system can lower
  the queue. For example, Linux lowers it to `net.core.somaxconn`.
- `wardrik person erase` names each count in the singular or the plural, for example
  `Erased shop-customers/@cust_2: 1 agent, 2 knowledge files.`
- A tool worker's confirmation can ask the person to type a phrase, and a worker can serve app
  policies that set how a person is asked about calls that the worker doesn't run, such as the
  calls to an MCP server's tools. See wardrik 0.1.30.
- The HTTP API answers `503` with `Retry-After` instead of `500` in three cases: an agent stops
  before it takes a message, an agent crashes while it wakes, or the Postgres store's pool drops a
  request's query. The SDKs send such a request again. See wardrik 0.1.30.
- `agent.calls` returns an empty list for a sleeping agent, and the agent stays asleep. See
  wardrik 0.1.30.
- Agent creates on a three-node cluster no longer fail with `500` when two writers take the same
  sequence number of the shared audit log. Before, about 2 in 1,000 creates failed. See wardrik
  0.1.30.
- On a cluster, a stream of an agent's events and a follow of a workflow run no longer miss an event
  that another node writes just after they start. Each node answers `agent_ask` questions only for
  the runs that end on that node, and an answer is no longer lost when a node stops during the run
  that answers it. See wardrik 0.1.30.
- A node that writes or reads a long log for the first time reads only the events after the log's
  saved activity, and on Postgres it finds the end of a log in one store read. See wardrik 0.1.30.
- A tool turn costs about the same CPU with 10,000 connected tool workers as with one. A call that a
  stopping worker refuses, or that reaches a worker whose token was revoked, goes to the next worker
  that offers the tool, so a rolling deploy of workers loses no call. See wardrik 0.1.30.
- `wardrik agent move` on a cluster runs the move on the node where the agent runs, tries it again
  up to three times, and starts the agent again where it ran if the move fails. A message to a
  sleeping agent waits up to 30 seconds for the agent to load, instead of 5. An agent stopped while
  a run waits on the model finishes that run when it starts again. See wardrik_core 0.1.17.

## 0.1.42 (2026-12-27)

- The dashboard's Nodes page shows a node's memory against its container's or pod's memory limit,
  where one is set. The Kubernetes guide and the Helm chart's values say to set
  `resources.limits.memory` and `agents.max_per_node`, because `agents.max_memory` measures the
  Kubernetes node's memory, not the pod's limit. See wardrik's changelog.
- A tool worker can connect with an app token and no `Wardrik-User` header. The worker serves the
  agents of every person in the token's org with no binding, so an app runs its tools for all its
  people on the token it already acts for them with. It serves no org agent and no person in
  another org, and every other route still refuses an app token without `Wardrik-User` with `401`.
- A tool worker that connects with an app token gets each call's `_meta.principal` as the person's
  ID in the app, as `cust_42`, the ID that the app sends in `Wardrik-User`. Before, it got the
  whole ID, as `shop-customers/@cust_42`. A call that acts for someone outside the token's org,
  such as an admin who asked the agent, keeps the whole ID. A worker that connects with a `user:`
  token still gets the whole ID. See wardrik 0.1.29.
- An idle tool worker connection holds about 10 KB, down from 1.9 MB at 1,000 workers and more as
  workers were added, so 10,000 workers no longer run a 16 GB container out of memory. A worker's
  WebSocket and an event stream also no longer keep a copy of the daemon's options. See wardrik's
  changelog.
- `wardrik person export PERSON` and `GET /v1/owners/{owner}/data` write everything the deployment
  holds about one person, as lines of JSON. `wardrik person erase PERSON` and
  `DELETE /v1/owners/{owner}/data` delete it: their tokens, agents, private conversations, secrets,
  saved settings, knowledge, chat installations and workflow runs. Erasing says what it kept and
  why, and writes `wardrik.person.erased` to the audit. The person can run both for themselves, and
  so can an app acting for them; only an `admin` binding covers another person.
  `WardrikDaemon.PersonalData` holds both operations.
- Removing an agent with `wardrik agent rm`, `DELETE /v1/agents/{agent}` or an agent's tools also
  deletes the agent's events and its record, which held its name and owner. Before, the events
  stayed until retention dropped them. See wardrik 0.1.29.

## 0.1.41 (2026-12-27)

- Breaking: a tool worker's results are trusted by default. After a worker tool returns, calls
  that the policy allows keep running without approval, where before every gated call asked a
  person. This loosens a security gate. A worker tool that declares open world
  (`openWorldHint: true`) still marks its results as untrusted content, and a worker can mark a
  single result with `_meta.labels: ["outside"]`. `http.trusted_workers` now defaults to `true`. To
  keep the old behaviour, set `http: {trusted_workers: false}` in `config.yaml`. See wardrik 0.1.28.
- The Helm chart runs a cluster: set `replicas` above 1, and the nodes find each other through a
  headless Service. The chart also takes agent files, policies and workflows in `files`, more
  environment variables in `env` and `envFrom`, a PodDisruptionBudget, a ServiceAccount, and with
  `rbac.computers` the rights that the Kubernetes computer adapter needs. A stopping node keeps
  answering for `preStopSeconds`, so a rolling upgrade drops no requests. See the new Run on
  Kubernetes guide.
- `WARDRIK_DIST_INTERFACE` takes an IPv4 address, such as `100.64.0.1`, as well as an Erlang
  address tuple.

## 0.1.40 (2026-12-27)

- The API's description, `openapi.json`, has valid examples for saving a computer. Before, each example
  had a `name`, which belongs in the request's path, so sending one as the body didn't fit the schema.
- `wardrik audit` lists each approval and denial of a waiting call, as `wardrik.interrupt.decided`. The
  entry names the person who decided. If an app token acted for them, `assumed_by` lists that token.
  Notify targets that get the audit's changes get these entries too.
- `wardrik audit` names the app, agent or file that acted for a person, as `acme/@ana via app:mzxw6ytboi`.
- Requests that make agents of the same name at the same time no longer race: one request makes the
  agent and the others get `409`. Before, a request could answer with the ID of an agent that another
  request had replaced, and that ID then answered `404`.
- The daemon serves `GET /favicon.ico`, so the dashboard and the sign-in page show an icon in the
  browser's tab.
- `kubernetes` in `config.yaml` runs computers as pods in a Kubernetes cluster instead of on
  Sprites, with `kubeconfig`, `context`, `namespace`, `pull_secrets` and `prefix`. Workflow runners
  that name a computer run their steps there too. `wardrik doctor` checks that the cluster answers.
## 0.1.39 (2026-12-26)

- `wardrik agent rm` deletes the agent's files too. Before, a new agent with the same ID could read
  the files of the agent that was removed. See wardrik 0.1.26.

## 0.1.38 (2026-12-26)

- A trigger in an agent file takes `history: clear`, which starts each run in a new conversation
  with no history. See wardrik 0.1.25.
- A command whose output goes to a reader that stops early, such as `wardrik status | head`, now
  exits with status 0 and prints no error.
- `wardrik trigger set` takes `--history keep` or `--history clear`.
- `wardrik broker connect URL` links the deployment to a credential broker. You approve the link in
  your browser, and the command seals the broker's secret, writes `broker` in `config.yaml` and
  restarts the daemon. Any broker can serve the link; the accounts guide describes its steps.
- If the credential broker lists MCP servers, the daemon saves them as the deployment's servers when it
  starts and after each `expires_in`, and removes those the broker no longer lists.
- While a call waits on the broker's `authorize` link, the daemon asks the broker again every 30
  seconds, so a broker on another network doesn't need to reach the daemon.

## 0.1.37 (2026-12-26)

- The lists of saved computers, APIs and channels read every agent's definition once for each tool, not
  one by one. `GET /v1/agents` and `GET /v1/agents/{agent}` give the `channels` an agent lists.

## 0.1.36 (2026-12-26)

- The dashboard's chat page names the open agent and the open chat at its top, and each name opens a
  menu that switches it. The sidebar no longer lists chats and agents. See wardrik_web 0.1.27.
- `GET /v1/agents`, `GET /v1/agents/{agent}`, `GET /v1/interrupts` and
  `GET /v1/owners/{owner}/agents` give each agent's `display_name`, which is its name unless its
  definition sets one. The dashboard shows it, and `wardrik doctor` names an agent that can't start.
- Lists of agents, conversations and waiting calls make the same number of queries for many agents as
  for a few. With 300 agents in Postgres, `GET /v1/agents` makes 9 queries. Before, each agent took
  several.

## 0.1.35 (2026-12-26)

- Slack and Discord show an agent without a `display_name` by its name, not by its ID, where a person
  picks who answers in a channel and in Slack's Home tab.
- `wardrik audit` shows agents by name.
- The dashboard shows agents by name in approvals, suggestions and nodes.
- An agent whose Anthropic model answers with thinking keeps running. Before, the agent crashed as it
  saved the answer, so it restarted and asked the model again.
- Agents' calls to Anthropic models ask Anthropic to cache the prompt, so an agent pays less for the
  instructions, tools and messages that it sends again within five minutes. `usage.cache_read` in an
  event says how many input tokens came from the cache. Token counts for Anthropic models include
  cached tokens, so budgets in tokens count the whole prompt.
- A change to only the settings under `models` applies while the daemon runs, both when someone saves
  it and when `wardrik reload` finds it in `config.yaml`. Before, the daemon restarted.
- `wardrik.message.completed` names the provider of the model that answered in `provider.name`, so an
  agent whose `model` is an endpoint, or whose call moved to a fallback, shows the model it used.
- A model call's span has `gen_ai.response.model`, and its `gen_ai.provider.name` is the provider of
  the model that answered.

## 0.1.34 (2026-12-26)

- The dashboard's sidebar takes less room. Its groups, the recent chats and the agents are folded until
  a person opens them. On a phone, the menu stays open while a person uses it.
- A chat folds the agent's thinking and tool calls into one line, and has buttons that copy an answer or
  a block of code. See wardrik_web 0.1.25.
- `wardrik dump` copies everything the store holds to a file while the daemon runs, and
  `wardrik restore` fills an empty store from it. Use them to back up, and to move between disk,
  Postgres and S3.
- A Helm chart, `oci://ghcr.io/wardrik-dev/charts/wardrik`, runs the server on Kubernetes.
- The Docker image has a tag for each minor version, such as `0.1`, that follows its releases.
- `WARDRIK_PASSWORD` sets the admin's password the first time the daemon starts, so an app connects
  with `http://admin:PASSWORD@HOST:4747` and no other setup. `WARDRIK_PASSWORD_FILE` reads it from a
  file. `wardrik password` and `PUT /v1/password` change it.
- `GET /health` answers while the daemon runs, and `GET /ready` once its agents are defined and its
  store answers. Neither takes a token.
- The Docker image reports that it's healthy within seconds of starting, not after 30, on Docker 25
  or later.
- The log no longer lists the internal steps of starting the daemon and each agent.
- `GET /v1/deployment/audit` takes `order=newest` and `ending_before`, and the dashboard's Audit page shows
  the newest entries at the top.
- `models.gateway`'s `fallbacks` and `max_concurrency` can name an endpoint from `models.endpoints`.
  Before, the daemon refused a `config.yaml` that did.
- `wardrik audit` lists the newest changes first, also with `--json`. `--limit` sets how many, 100 by
  default, and `--before` lists the ones before them. It listed only the oldest 100 before.

## 0.1.33 (2026-12-26)

- The dashboard's sidebar lists its pages by what they are for: the work at the top, then what agents
  can use, then rules and keys, then the deployment. Every page keeps its address.
- The chat beside a settings page has a round button and a Details menu, which opens the conversation
  on the full page, and a settings page no longer shows blank buttons beside **Start from**. See
  wardrik_web 0.1.24.

## 0.1.32 (2026-12-25)

- When the daemon can't describe why something failed, the message gives a key, such as
  `fail_k3m9q2x7v4bnq5r`. `wardrik failure KEY`, `GET /v1/deployment/failures/{key}` and the
  assistant's `failures_get` tool read the failure for an hour after it happened. Anyone signed in
  may read a failure, because only its key reads it.

## 0.1.31 (2026-12-25)

- An MCP server reached over HTTP, such as one a connected account gives, no longer fails with
  "socket closed" after it sat idle, and a server that can't connect says why. See wardrik 0.1.19.

## 0.1.30 (2026-12-24)

- A channel takes `joining`, the message shown to a member it doesn't map to a user, such as where
  to link their account, in `config.yaml` and over the HTTP API.

## 0.1.29 (2026-12-24)

- The assistant gives a worker a computer by adding a computer that already exists, such as
  `linux`, to the worker's tools, and saves a new computer only when the work needs other software.

## 0.1.28 (2026-12-24)

- A URL can carry the token, as in `https://wdk_...@agents.example.com` or
  `https://:wdk_...@agents.example.com`, so one `WARDRIK_URL` reaches the daemon. The HTTP API
  takes the token as `Authorization: Basic` too, as the password with any name or as the name
  with no password, so `curl $WARDRIK_URL/v1/agents` works without a header. The `wardrik` command
  reads the token from `WARDRIK_URL` the same way. If `WARDRIK_TOKEN` gives a token too, the
  command stops and says which to remove.
- `POST /v1/owners/{owner}/computers/{name}/prepare` runs a computer's setup now, so that each
  computer an agent starts from it starts in seconds. If a setup command fails, the request returns
  `503` with what the command printed. `wardrik computer save` prepares the computer after saving it,
  and `wardrik computer prepare NAME` prepares one that was saved another way.
- `sprites.registries` in `config.yaml` names private registries that computers' images come from,
  each with the deployment's secret that holds its login, so a computer can start from a private
  image. `wardrik vault setup` asks for each login. A computer with `network` rules also reaches the
  hosts that its image's registry serves the image from.
- The dashboard's Computers page starts a computer from Node, Python or a small Debian, prepares
  each computer it saves, and has a **Test** button that prepares a computer again. The input that
  saves a computer lists those starters as `examples`.
- `wardrik computer save --devcontainer FILE` takes a computer's image and first setup command
  from a `devcontainer.json`. The assistant's `computer_save` tool says to start from a project's
  `devcontainer.json` the same way.

## 0.1.27 (2026-12-24)

- `timezone` in `config.yaml` sets the deployment's time zone, `Etc/UTC` unless set. People can also
  change it on the Settings page, with `wardrik config save` or over HTTP. Agents work in it unless
  an agent file sets `timezone`, and triggers, workflow schedules and budgets without a `timezone`
  read their times in it. Installing a pack offers it as the pack's time zone.
- `wardrik doctor` suggests a `timezone` when the deployment has none and every trigger that sets a
  time zone sets the same one.
- The dashboard shows times in the deployment's time zone, with the zone's abbreviation beside
  each time for a reader whose browser is in another zone.

## 0.1.26 (2026-12-24)

- A Discord channel takes `signing_secret` and `api_url`, so a relay can send it Discord's events
  over HTTP and serve Discord's API. See `wardrik_discord`.
- Every deployment has a built-in computer named `linux`, which can build and check most projects
  from scratch. An agent gets it when its `tools` list `linux`. An entry named `linux` in
  `config.yaml`'s `computers` replaces it. Saving a new computer named `linux` is refused, because
  the name is taken. A computer named `linux` that an owner saved before keeps working for that
  owner's agents.

## 0.1.25 (2026-12-24)

- The daemon exports traces over OTLP when `OTEL_EXPORTER_OTLP_ENDPOINT` or
  `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` is set, and reads the other standard `OTEL_*` variables.
  The traces cover HTTP requests and Postgres queries. Without an endpoint, the daemon starts no
  exporter. See "Export telemetry" in the docs.
- With OTLP export on, each turn is an `invoke_agent` span, with a span for each model call and
  tool call. The spans take the IDs of the turn's `traceparent` and carry IDs and token counts,
  never content.
- The daemon exports its logs over OTLP when `OTEL_EXPORTER_OTLP_ENDPOINT` or
  `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` is set. A crash's log record carries `exception.type`,
  `exception.message` and `exception.stacktrace`.

## 0.1.24 (2026-12-24)

- Chat messages show the time they were sent, in the reader's own time zone. A wide table in an
  answer scrolls in its own box, long words and errors wrap on a phone, and the chat reads a
  little larger. See `wardrik_web` 0.1.20.

## 0.1.23 (2026-12-23)

- A channel in `config.yaml` takes `type: discord`, with the bot's token as `token`. Agents
  answer in Discord threads and direct messages, and ask there before a call they can't make
  alone. They show surfaces there, the deployment's operations are slash commands, and notices
  can ping `@here`, a role or a user. See `wardrik_discord` 0.1.0.
- `wardrik doctor` asks each channel's adapter how it takes its chat app's events.
- A workflow run that runs again just after it ended no longer waits forever. See `wardrik`
  0.1.17.

## 0.1.22 (2026-12-23)

- The dashboard is `wardrik_web` 0.1.18: on a touchscreen, Enter in the message box starts a new
  line, the chat page has a Details menu beside the message box, and the agent page's tabs stay
  at the top while its runs or timeline scroll.

## 0.1.21 (2026-12-23)

- Roles take the kind `suggestion`. The built-in `workers` and `maintainer` roles read and make
  suggestions, and people accept or decline their own.
- `name` in `config.yaml` or the saved settings is the name that people see for the deployment:
  the title of its MCP server, the name of each OAuth client that it registers unless
  `oauth.client_name` is set, and the title of its sign-in page. It's `Wardrik` unless set.
- The assistant's instructions, the tools' descriptions, the API's descriptions and the CLI's
  messages no longer name the product. They say "the deployment" or "the daemon".
- `wardrik_about` answers the deployment's `name`.
- `WardrikDaemon.Config` keeps `port`, `ip` and `trusted_workers` under `http`, as `config.yaml`
  does.
- `wardrik suggestion ls`, `show`, `accept` and `decline` go through suggestions. The dashboard's
  Approvals page shows each open suggestion with Accept and Decline.
- The assistant gives each worker it sets up a weekly `review` trigger, in which the worker
  suggests a way to help more. The assistant's checks look across the deployment for a
  suggestion, and on a deployment without workers it suggests a first worker. It can list and
  read suggestions.
- A suggestion's steps can create an agent with `agents.create`.
- `agents.create` refuses a field that isn't a definition key, before it creates anything.

## 0.1.20 (2026-12-22)

- `wardrik workflow view` and `watch` mark a skipped job as skipped, and a pack's install preview
  lists each workflow's jobs in the order they run.
- `wardrik workflow run` says when the run waits for the run in progress of its concurrency group.
- A pack's `workflows/` folder holds workflows. Installing renames them and their steps' agents
  with `--as` and `--prefix`, saves them after the agents, refuses names the owner's org already
  uses, and stops before saving anything when one doesn't read. The preview lists them.
- A pack's `{{name}}` placeholders no longer match inside a workflow expression, `${{ }}`.
- Workflows start runs on `on.schedule` and `on.webhook`. A run of a workflow in `workflows/` acts
  as the deployment. `wardrik workflow runs` and `wardrik workflow view` show `webhook` or
  `schedule` as who started a run.
- `wardrik workflow` lists, checks, saves and removes workflows, starts runs, lists a workflow's
  runs, shows a run, watches a run until it ends, cancels and reruns runs, and shows a workflow's
  stats. `workflow watch` and `--watch` exit with status 1 when the run doesn't succeed.
- The `assistant` tool set has `ops/workflow_runs.stats`.
- `runners` in `config.yaml` declares where the `run:` steps of workflow jobs run. A runner is
  either `computer: NAME`, which gives each run a new computer with the settings of a computer in
  `computers`, or `local: true`, which runs steps on the daemon's machine in a new directory in
  `runs/` in the data directory.
- Each file in `workflows/` is a workflow that the deployment owns. `wardrik reload` reads the
  files again. If a file isn't a valid workflow, the reload names the file and says what to fix.
- A workflow step's `agent` is the name or the ID of an agent in the org of the run's owner, for
  example `agent: triager`. The deployment's workflows use the agents of the daemon's own org.
- The dashboard has a Workflows page. The assistant reads, saves, removes and runs workflows with
  its `ops/workflows.*` tools, and follows, cancels and reruns their runs with its
  `ops/workflow_runs.*` tools.
- Roles can name the kinds `workflow` and `runner`. The built-in `workers` and `maintainer` roles
  allow `read`, `put`, `delete` and `run` on `workflow`. An owner can manage their own workflows.
  A workflow run acts as the person who started it. Runners belong to the deployment, so only a
  binding in `deployment` or `"*"` can allow `use` on a runner.

## 0.1.19 (2026-12-22)

- A webhook trigger's `when` in an agent file or `config.yaml` is an expression on `event`, the
  request's JSON body, such as `when: "event.action == 'opened'"`. A `when` written as policy
  conditions, such as `when: "action = opened"`, is refused, and the problem shows the expression
  to write instead. See the Expressions reference.

## 0.1.18 (2026-12-22)

- The daemon defines its agents as it starts without checking `config.yaml` for changes first, so
  `[:wardrik_daemon, :started]` always follows the agents' definitions. Before, a change found at
  that moment restarted the daemon after the event, before any agent was defined.
- A pack's account may list `gated` and `except` names under `server`. Installing the pack adds
  those names to each server that the account uses, and never changes any other setting of the
  server. When one of the owner's servers lacks some of the names, the install saves the server
  again with them. When a server from `config.yaml` lacks some of the names, or when a server
  doesn't exist, the install stops before it saves anything. A pack whose account lists any other
  setting under `server` is refused.
- `packs.preview` and `packs.install` list two more kinds under `missing`, and the install saves
  nothing while either has an entry. `credentials` lists each credential that a pack's computer or
  API needs and that the owner has no OAuth app or broker credential for. `channels` lists each
  channel that an agent's `notify` posts to when no workspace in it is connected for the owner or
  its org.
- A pack whose policy the owner already saved with the same rules keeps that policy, so an
  install that stopped partway can run again.
- After a request whose body was larger than about 8 KB, the next request on the same connection
  got a 400 or no answer. The daemon now reads each body in full. This stopped
  `wardrik pack install` for larger packs, such as sentry-fixer.
- `wardrik pack install NAME|PATH` installs a pack from the main branch of wardrik-dev/packs, or
  from a folder. It shows the pack's agents, policies and needs, asks before it changes anything,
  asks the pack's questions, secrets and accounts, adds the pack's `local` settings to
  `config.yaml` and restarts the daemon, and then shows the reply to the pack's first message.

## 0.1.17 (2026-12-22)

- `POST /v1/owners/{owner}/packs/preview` shows what installing a pack would do, and
  `POST /v1/owners/{owner}/packs` installs it: its secrets, servers, APIs, computers, notify
  targets, policies, agents with their triggers and files, and its first message. Each part is
  saved by its own operation, as the caller.
- A pack with `local` settings installs once the daemon's `config.yaml` holds them. Before, such a
  pack was refused. When a setting is missing, the install names it and saves nothing.
- `packs.install` and `packs.preview` take `as`, which names the agent of a one-agent pack, and
  `prefix`, which goes before the name of every agent. The pack's policies, notify targets and
  `agent:NAME` references are renamed to match.
- An account slot's `server` settings are added to the servers the slot uses. An owner's server
  that lacks them is saved again with them. A server from `config.yaml` that lacks them, or a
  server that doesn't exist, stops the install before anything is saved.
- An agent's `self/*` tools work without a binding: an agent reads itself and sets and removes its
  own triggers, and its policy decides whether each change waits for a person. Before, an agent
  with no binding for `agent:NAME` got "There's no agent" from each of these tools.
- A webhook trigger can check an HMAC-SHA256 signature in a header that it names. On the dashboard,
  deleting, removing, clearing and disconnecting ask first in a dialog, and the Knowledge, Policies
  and Connections pages have the chat with the assistant. It comes with wardrik 0.1.13 and
  wardrik_web 0.1.13.

## 0.1.16 (2026-12-21)

- A person's conversations with an agent are private to them: the dashboard, the CLI and Slack
  show others that a private conversation exists, and not what it says. An agent working for that
  person reads their other private conversations. It comes with wardrik 0.1.12, wardrik_web 0.1.12
  and wardrik_slack 0.1.2.
- Agents show tables and labeled values with the tool `show`, and icons draw as Material Symbols
  shapes on the dashboard. Slack shows surfaces in the thread, and a click on one goes back to the
  agent.
- The dashboard's settings pages have a chat with the assistant of the person's org beside them.
  When the assistant saves a server, notify target, OAuth app, computer, API or channel, the
  page's form fills in from the assistant's call and then shows the saved item or the error.
- An agent file's `base` names built-in instructions that come before its body, and each release
  keeps them up to date. `base: assistant` gives the assistant's.
- `wardrik init` writes `base: assistant` in place of a copy of the assistant's instructions, and
  `--instructions FILE` writes the file's text into the body. See the upgrade step to follow the
  release.
- `wardrik agent conversations` and `wardrik agent ls --all` show "Private conversation" for a
  conversation that is private to someone else.
- Chat channels link a chart that an agent shows to the conversation on the dashboard's chat page,
  when the dashboard is on.

## 0.1.15 (2026-12-20)

- `wardrik agent conversations [AGENT] [--search TEXT]` lists conversations by title, the one with
  the latest message first.
- `wardrik approval ls` names each conversation by its title.
- `wardrik agent ls` counts each agent's conversations, and `--all` lists them by title and ID.
- The `settings` tools include `server_remove`, `notify_target_remove`, `oauth_app_remove`,
  `computer_remove`, `api_remove` and `channel_remove`, in the group `settings_remove`. Each asks a
  person unless the policy allows it, as the saves do.
- The built-in roles `workers` and `maintainer` remove the servers, notify targets, OAuth apps,
  computers, APIs, channels and knowledge they save.
- The roles `workers` and `maintainer`, the policies `careful`, `balanced` and `hands-off`, and the
  tools entry `assistant` are built in, and each release keeps them up to date. `wardrik init`
  writes the bindings, `defaults.policy` and `tools: [assistant]`, and no longer writes the roles
  or a policy file. A role or policy declared with the same name replaces the built-in one. See
  the upgrade step to follow the release.
- `wardrik policy ls` and the dashboard say `config` for a policy from the deployment's
  configuration, in place of a file path.
- `wardrik doctor` no longer checks the assistant's tools.
- The health check reads each agent file against the notify targets, MCP servers, channels,
  computers and APIs that people saved in the running daemon, not only those in `config.yaml`. An
  agent whose `notify` names a saved target no longer fails the check.
- Agents show people cards, forms, buttons and charts in the chat with the tool `show`, and a
  click goes back to the agent. It comes with wardrik 0.1.11 and wardrik_web 0.1.11, whose chat
  draws the surfaces and shows a sent message once.
- The dashboard and Slack's Home tab list conversations by title, and the chat lists recent chats
  across agents. It comes with wardrik_web 0.1.11 and wardrik_slack 0.1.1.

## 0.1.14 (2026-12-20)

- A deployment with a `base_url` lets people sign in to MCP servers and APIs with OAuth, and add OAuth
  apps, without an `oauth` section in `config.yaml`.
- `config.save` takes every default for agents, the orgs and what their agents get, and which
  agents' workspaces others mount.
- The assistant that `wardrik init` writes runs the whole deployment: it saves its settings, model
  prices, APIs and channels, reloads `config.yaml`, moves agents, removes policies, and stops, clears
  and forgets the org's agents. Its deployment role is `maintainer`. Removing something asks a
  person under the balanced and hands-off policies.
- The assistant knows that a server people sign in to with OAuth needs no secret, and starts the
  sign-in as soon as it saves the server, with the link in its answer.
- `wardrik server save` prints the link that signs in to a server saved with `--oauth`.
- A saved MCP server keeps its `timeout`, `max_result_bytes`, `gated` and `cost`.
- The dashboard comes with wardrik_web 0.1.10: an agent's page has Waiting calls and Knowledge
  tabs, its timeline says who approved or rejected each call, the Settings page has a field for
  every default, a collapsible row opens from anywhere on it, and it draws A2UI 1.0 surfaces, such
  as the card with a sign-in link.

## 0.1.13 (2026-12-20)

- The dashboard's first render of a page reads the page's query, so a link to an agent's tab, run
  or conversation opens on it at once, and loads only what it shows.
- `agent_create` makes a worker for whoever the calling agent works for. A person's own assistant
  makes workers that are the person's: private to them, and working for them, also on a schedule,
  with their own accounts.
- The new tool `org_agent_create` makes a worker for the whole org. `wardrik init`'s assistant has
  it, and uses it only when someone asks for an agent for their team or org.
- `POST /v1/owners/{owner}/agents` takes `from`, the ID of another agent of the org. The new agent
  gets that agent's definition without its triggers and notify targets, and is defined again
  whenever that agent is.
- An agent made from another, as each person's own assistant is made from `assistant`, is bound as
  that agent is. Before, a person's own assistant had no bindings, so it couldn't make agents or
  reach the org's. It still can't reach another person's things.
- `org_agent_create` from a person's own assistant is also checked as that person, so it makes the
  org's agents only for a person who may.
- On a trusted MCP server, the results of a tool annotated `openWorldHint: true` are labelled as
  outside content, as an untrusted server's results are.
- The dashboard comes with wardrik_web 0.1.9: an agent's page opens on its runs, across all its
  conversations, with the last 30 days charted; each run opens its steps; a Conversations tab lists
  the agent's conversations; and the Access tab links to the pages that manage each thing.

## 0.1.12 (2026-12-19)

- An agent's page in the dashboard opens about half a second sooner. Finding the node that runs
  each agent no longer reads every saved agent's whole state, so `deployment.nodes` takes a few
  milliseconds however long the agents' histories are.

## 0.1.11 (2026-12-19)

- A recurring trigger skips a run while its agent is busy, unless it sets `overlap`. Before, the
  next run cancelled a turn that waited on a person. A trigger saved before this release keeps
  `overlap: settle`.
- An agent file can set `approval_timeout`, the seconds a turn waits for a person, or `infinity`.
- A node takes no new agents once 85% of the machine's memory is in use.
- People can save where agents that don't set `notify` send their notifications while the daemon
  runs, as `defaults.notify` in the saved settings: a list of routes, each with `to` and `on`.
  Saving checks that each target is one that the deployment keeps, or a channel's room.
- Agents keep much smaller histories. A finished turn's reasoning is removed unless the agent sets
  `keep_reasoning: true`, and a running turn's checkpoint no longer saves the whole conversation
  again. A conversation that was saved before is made smaller the next time it's read.
- Agents use far less memory. Saving an agent writes only the part of its conversation that
  changed, an agent compacts its memory as soon as it has nothing to run, and waking an agent no
  longer copies the running instance. 300 agents that woke at once took about 1 GB, and now take
  about 90 MB.
- When one of its tools needs an account that a person hasn't connected, the assistant that
  `wardrik init` writes calls the tool anyway, and the chat asks the person to connect the account,
  instead of the assistant pasting sign-in links. An
  assistant file that `init` wrote before keeps its instructions.
- The dashboard comes with wardrik_web 0.1.8: a call that waits for a person to sign in shows a
  button to connect the account, the chat reads a long conversation a page at a time and follows
  its changes as they come, a sent message or decision shows at once, and Settings has a Notify
  field in Agent defaults.

## 0.1.10 (2026-12-17)

- The dashboard comes with wardrik_web 0.1.7: the Model prices page searches models by name, and the
  owner menu says how many items each owner has, and calls the deployment "Whole deployment" and the
  signed-in person "You".

## 0.1.9 (2026-12-17)

- Orgs and the deployment save chat apps, such as Slack apps, while Wardrik runs, with `channels.list`,
  `channels.put` and `channels.remove`, `wardrik channel`, and the assistant's `channel_save`. A
  saved app starts at once on every node, reads the owner's secrets each time it uses them, and
  can't be removed while an agent lists it.
- People can save where agents' events are posted while the daemon runs, as `events` in the saved
  settings: on the dashboard's Settings page, with `wardrik config save`, over HTTP, or by asking the
  assistant. Without a `secret`, each request is signed with the deployment's secret `EVENTS_SECRET`,
  read for each request, so a new one works at once. `events.secret` in `config.yaml` still works.
- An MCP server with many tools needs much less memory. Each tool held its own copy of the configuration.
- Orgs and people can save computers for their agents while the daemon runs, with
  `wardrik computer save`, over HTTP, on the dashboard's Computers page, or by asking the assistant. An
  agent uses one with its name in `tools`. A computer's commands can get the owner's API keys and tokens
  from OAuth apps.
- Orgs and people can save HTTP APIs for their agents while the daemon runs, with `wardrik api save`,
  over HTTP, on the dashboard's APIs page, or by asking the assistant. The API's OpenAPI or Discovery
  description must be at a URL. The daemon reads it when the API is saved, and again after a restart,
  and refuses an API that takes more than 20 MB of memory once read. Owners that save the same API
  share one copy. Each call can use the owner's API key, or the token of the person the agent works
  for.
- Roles can name the `api` kind.
- The Sprites token can be a secret. Seal it with `wardrik vault put SPRITES_TOKEN --for api_key` and
  agents use it from their next call. `sprites.token` in `config.yaml` still works.
- `sprites.base_url` in `config.yaml` sends requests for computers to another address, such as a proxy.
- Roles have a new kind, `computer`.
- People can save where the images and videos that agents share are kept, while the daemon runs. Set
  `media` on the dashboard's Settings page, over HTTP or with `wardrik config save`. Seal its keys as
  the deployment's secrets `MEDIA_TOKEN`, or `MEDIA_ACCESS_KEY_ID` and `MEDIA_SECRET_ACCESS_KEY`. `media`
  in `config.yaml` still works, and no longer needs its keys there.
- `wardrik config show` and `wardrik config save FILE` read and save the settings that can change while
  the daemon runs.
- The assistant has the tools `config_read` and `config_save` for the same settings. They work once its
  role has the verbs `read` and `save` on `deployment`.
- The dashboard's Health page also checks the saved settings. Before, it checked only `config.yaml`.

## 0.1.8 (2026-12-17)

- What a person owns is now private: their agents, secrets, MCP servers and the rest. A role that a
  binding gives in an org covers what the org owns, and no longer what the org's people own. This also
  applies to `operator`, and to the role that `wardrik init` gives the assistant. Only the person, agents
  that they own, and the `admin` role can reach it. Everyone else gets `404`. A tool worker also no
  longer serves other people's agents. To share an agent, create it with the org as its owner.
- If an MCP server's tool definitions are larger than 4 KB together, agents open its tools when they
  need them, with the tool `tools_open`. To send all of an agent's tools with every model call, set
  `tools_on_demand: false` in its file, or under `defaults` in `config.yaml`.
- MCP servers no longer take `knowledge: true`, and `wardrik server save` no longer takes `--knowledge`.
  Before you upgrade, remove the line from `config.yaml`, and remove each server that was saved with the
  option. Otherwise the daemon doesn't start. To let an agent use a server such as a wiki, list it in the
  agent's `tools`, as `wiki/*`.
- An agent can use an MCP server in the same turn that it connects to it.
- Agents also open their `ops/` tools and their `settings` tools when they need them. This makes each
  model call of the assistant that `wardrik init` creates much smaller.
- Agents open the tools of an API under `rest` when they need them, so you can offer a whole API.
- A large API under `rest` no longer takes gigabytes of memory each time an agent calls a tool.
- An agent no longer fails when an API under `rest` takes long to send its description.

## 0.1.7 (2026-12-16)

- An agent that opens a knowledge source gets a short list of the source's tools, and opens only those it
  needs. It connects to the source by itself.
- An MCP server added at runtime can use a credential from your broker, with
  `wardrik server save --broker CREDENTIAL` or over HTTP. The broker's `credentials` takes globs, such
  as `team-*`.
- When a call waits for a sign-in, `wardrik agent ask` no longer also shows it as failed.
- On the dashboard, only the pages in the sidebar scroll. The top and the bottom stay in place.

## 0.1.6 (2026-12-16)

- You can mark an MCP server added at runtime as trusted, with `wardrik server save --trusted`, on the
  dashboard or over HTTP. An agent that reads the server's results can then still call its gated
  tools without approval. It requires the `trust` verb on `mcp_server`, which the `admin` and
  `operator` roles have.
- Every agent gets the conventions and documents that its org and the deployment share. Write them
  with `wardrik knowledge`, on the dashboard's Knowledge page, or let the assistant write them.
- With `knowledge: true` on an MCP server, or `wardrik server save --knowledge`, every agent that can
  use the server can open it to search it. Its tools aren't sent to the model until then.
- `wardrik init` lets the assistant write shared knowledge. For an earlier setup, add
  `ops/knowledge.list` and `ops/knowledge.put` to its tools, and `knowledge` to the kinds of the
  `workers` role's `[read, put]` rule.
- On the dashboard, you choose an agent's model, and the default model, by searching for its name. The
  list has the models of the providers that Wardrik has a key for, and your model endpoints.
- "New agent" and "Save as new agent" on the dashboard create the agent. Before, they answered that there's
  no such agent.

## 0.1.5 (2026-12-16)

- `GET /v1/health` returns what `wardrik doctor` checks, and the secrets that the deployment needs and
  doesn't have.
- `GET /v1/config` also returns `schema`, which describes the settings that you can save.
- The dashboard's Health and Settings pages moved to `/web/health` and `/web/settings`.

## 0.1.4 (2026-12-16)

- If you send a message again with the same ID, the agent ignores it, and the response's cursor still
  leads to the first message's reply. Before, the agent answered the message again.
- If an agent is too busy to confirm a message within 5 seconds, the API answers `503`. Before, it
  answered `500`.

## 0.1.3 (2026-12-16)

- `wardrik init` returns once the daemon has the assistant, so `wardrik ls` lists it and
  `wardrik ask assistant` finds it straight away. In 0.1.2 they could say there was no such agent
  for a few seconds. That release has no Docker image or download.

## 0.1.2 (2026-12-16)

- An agent's page on the dashboard has a Files tab, which shows, searches, edits, uploads and
  deletes the files in its workspace. Markdown files show as formatted pages.
- The dashboard has a Health page. It runs the checks `wardrik doctor` runs, and asks for each
  secret the deployment needs that nothing holds, as `wardrik vault setup` does.
- You can paste an `.env` file on the dashboard's Secrets page and choose which of its variables
  to save. The ones the deployment needs are already chosen.
- The dashboard's Configuration page says when you may not read it. It crashed before.
- `computers` in `config.yaml` names computers for agents to work in, on Sprites. Each is a tool
  group of the same name, so an agent file lists `tools: [app]` and gets `app__run`,
  `app__write`, `app__view`, `app__serve` and `app__delete`. `sprites.token` is the
  access token. See `WardrikDaemon.Config.Computers`.
- A computer's `secrets` gives its commands environment variables from credentials and sealed keys,
  as `{GH_TOKEN: {credential: github}}`.
- `media` in `config.yaml` names an S3 bucket, such as one on Cloudflare R2, for the images and
  videos agents share. Their computers get `app__share`, which returns a link for a pull request.
  Anyone with the link can open the file until it's deleted, after 30 days unless `keep_days` says
  otherwise. `wardrik doctor` checks the bucket.
- `media` can name an HTTP service instead of a bucket, as `{url: ..., token: ...}`. The service gives
  out the upload links, so the daemon doesn't hold the bucket's keys. See
  `WardrikComputer.MediaService`.
- `events` in `config.yaml` posts every agent's events, and the changes the audit records, to a URL
  as they happen. Requests are signed, and hold up to 100 CloudEvents. `types` picks which events
  to send. See `WardrikDaemon.EventWebhook`.
- Agents with a computer say in a pull request what they checked, and what they didn't test.
- `orgs.<org>.computers` gives a computer to an org. A computer no org lists is the deployment's
  org's.
- `wardrik doctor` checks that Sprites accepts the token.
- A message sent just after the daemon starts keeps its stream. The daemon used to revoke the
  command's token moments after it opened its port, which ended the stream.
- Replies keep the address of an image, as `![name](url)`. Output that isn't a terminal also gives
  each link's URL after its words.
- `wardrik restart` stops the daemon and starts it again. It restarts the systemd service if that
  runs the daemon.
- `wardrik init` waits for a running daemon to restart before it asks the assistant its first
  question. It used to ask too early, and then blame the model provider's key.
- `wardrik stop` returns once the daemon's process has ended, so `wardrik stop && wardrik start`
  works. `wardrik start` says when the daemon is already running.
- A command run while the daemon starts up or stops says so, and gives its pid.
- The dashboard works behind a proxy that ends TLS and sends `x-forwarded-proto`. Its pages used to
  load there but never connect.
- A crash in web search, the model gateway, a coding agent, a REST API, a computer or `events`
  restarts that part alone. Before, it restarted every agent.
- The dashboard has a Model prices page. Use it to set what a model costs when the catalog has no
  price for it, such as `zai_coding_plan:glm-5.3-flash`, so that its runs record a cost. Prices in
  `config.yaml` stay as they are, and open read-only.
- A dashboard page whose event stream ends connects again after 5 seconds.
- The dashboard's Agents pages show each agent's name instead of its ID.
- The dashboard has a Settings page. It sets how many agents a node runs, timeouts, how long events
  are kept, the agents' default model, the model gateway and model endpoints. Saving a change
  restarts Wardrik on every node to use it. A setting in `config.yaml` wins over a saved one.
- `GET /v1/config` and `PUT /v1/config` read and save the same settings.
- `models.gateway.max_per_provider` sets how many calls a node makes to one provider at the same
  time, which is 64 unless set. Calls over it go to a fallback, or wait their turn. Before, a call
  over 64 always waited, and the number was fixed.
- If `config.yaml` or a policy doesn't read, the answer to a reload says why in `problems`. Before,
  only the log did.
- A whole number works for a setting that takes a decimal, such as `temperature: 1`.

## 0.1.1 (2026-12-15)

- The dashboard's chat page stays responsive on a long conversation while an answer streams in. Its
  sidebar scrolls, and shows the 10 newest conversations until you open the rest.
- The dashboard turns the 1Password extension off on its pages, so it no longer fills fields there.
- Releases no longer include a build for Macs with an Intel processor. Version 0.1.0 is the last with one.
  On those Macs, run the Docker image.
- If a provider rejects a prompt as too long, the history is summarised and the model is called once
  more. Before, the turn failed.
- A model call that the provider rejects as its stream opens isn't retried when a retry can't help,
  such as after a 400. After a 429, the retry waits as long as the provider's `Retry-After` says.
  Before, the rejection was retried like a broken connection.
- `compaction` takes `model`, the model that writes the summaries, and `model_options`, the options
  for its calls. For example, `compaction: {model: "anthropic:claude-haiku-4-5"}` writes the
  summaries with a cheaper model than the agent's.
- Compaction is skipped while the history it would summarise is no longer than the part it keeps,
  unless the prompt fills 90% of the window. Before, an agent whose instructions and tools were
  longer than `at` wrote a summary before almost every model call.
- `wardrik vault setup` asks for the API key of a `compaction` model's provider.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Releases include macOS builds, for macOS 15 or later on Apple silicon and Intel. `install.sh` installs them, and
  Homebrew does too: `brew install wardrik-dev/tap/wardrik`. Each release that isn't a
  pre-release updates the formula in wardrik-dev/homebrew-tap. `brew services start wardrik`
  runs the daemon as a service; on macOS, `wardrik service` says so in place of systemd.

## 0.1.0-rc.40 (2026-12-14)

- The assistant `wardrik init` writes turns limits stated in plain words into policies for its
  workers: it checks a policy, replays it against a worker's recent calls, and saves it with your
  approval. It also pauses and resumes a worker's triggers. Its tools gain
  `ops/agent.trigger_pause`, `ops/agent.trigger_resume`, `ops/policies.list`,
  `ops/policies.check`, `ops/policies.put` and `ops/agent.policy_replay`, and its `workers` role
  gains `read` and `put` on `policy`. `wardrik doctor` names the tools an existing assistant file
  leaves out; add `policy` to the role's kinds in `config.yaml` by hand.
- `wardrik agent follow` says "Following" once it follows the agent. Before, it could say so
  first, and miss what the agent did right after.
- The dashboard edits MCP servers, secrets, notify targets and OAuth apps in place. An entry from
  `config.yaml` opens read-only, with "Save as new" to save a copy under a new name.
- The dashboard opens an agent from `agents/` read-only, with "Save as new agent". The new agent
  gets the definition, but not the triggers.
- Breaking: `wardrik server save`, `wardrik notify save` and `wardrik provider save` replace
  `server add`, `notify add` and `provider add`. Each adds the item, or replaces the owner's item
  with the same name.
- Breaking: the `settings` tools `server_save`, `notify_target_save` and `oauth_app_save` replace
  `server_add`, `notify_target_add` and `oauth_app_add`. Policies that name the old tools need
  the new names.
- Breaking: a role that allows `add` on `mcp_server`, `notify_target` or `provider` now needs
  `put`. `wardrik init` writes `put` for the assistant's role. Change `add` to `put` in an
  existing `config.yaml`.
- `docs.search` and `docs.read` search and read Wardrik's documentation, at `GET /v1/docs` and
  `GET /v1/docs/page`. Every caller with a token may use them. MCP clients get them as
  `docs_search` and `docs_read`.
- MCP clients get instructions that say what Wardrik is, which tools to use, and to read the
  documentation before writing an agent definition, a policy or a trigger.
- Model calls, MCP servers, feeds, webhooks and every other outgoing request try IPv6 first, then
  IPv4. The daemon now reaches hosts that have only an IPv6 address, where it failed with
  `nxdomain` before.

- `wardrik mcp serve` serves the daemon to an MCP client over stdio, with the access the
  `wardrik` command has. Connect Claude Code with
  `claude mcp add --scope user wardrik -- wardrik mcp serve`, or Codex with
  `codex mcp add wardrik -- wardrik mcp serve`. You don't need a token.
- `wardrik mcp` shows that command for each MCP client it finds, and `wardrik init` shows it too.
- The `wardrik` command writes its logs to standard error. Standard output carries only what the
  command answers.
- The API and the dashboard can't change an agent that a file in `agents/` declares. Before, the
  API accepted the change, and the next reload lost it. To change the agent, edit its file and
  run `wardrik reload`. To manage the agent through the API instead, delete its file, run
  `wardrik reload`, and create the agent again. The audit names the file in `assumed_by` for
  each change that a reload makes.
- The dashboard has a Policies page. It lists each policy and the agents that use it, and edits a
  policy as YAML, checked as you type. Files in `policies/` stay read-only there; save an edited
  copy under a new name instead.

- The Configuration page colors `config.yaml` and the policy files.
- `wardrik policy ls` has a USED BY column, which names the agents that use each policy.
- An app token, `app:ORG`, lets your app act for the people of an org with one token. Each
  request names the person in the `Wardrik-User` header, by their ID in your app, and reaches
  only what that person owns. Give your app's users an org of their own, and make one with
  `wardrik token create NAME --subject app:shop-customers`.
- `me` names the caller wherever an owner goes, as `/v1/owners/me/agents`.
- `wardrik policy save FILE` saves a policy for an org's agents without a reload. `policy ls`,
  `policy check` and `policy rm` list, check and remove saved policies. You can't save a policy
  with the same name as a file in `policies/`.
- Roles can grant the `policy` kind.
- `wardrik policy replay AGENT FILE` shows which of an agent's past tool calls an edited policy
  would decide differently.

## 0.1.0-rc.39 (2026-12-13)

- `wardrik agent follow` and `wardrik agent ask` reconnect when the connection to the daemon
  drops, as when a node of a cluster stops, and go on after the last event they showed. Before,
  they stopped with an error.
- `wardrik agent clear` no longer fails with an internal error just after the agent's node
  restarted.
- The docs moved to docs.wardrik.tech, and the install script to wardrik.tech/install.sh. The
  `docs_read` and `docs_search` tools read docs.wardrik.tech. wardrik.dev redirects there.

## 0.1.0-rc.38 (2026-12-11)

- A `wardrik.tool_call.decided` event says what a policy decided about each tool call, and the
  rule and policy that decided it.
- A judge's `wardrik.evaluation.completed` event has `questions`: each question's text.
- `wardrik.interrupt.resolved` has the `tool_call_id` of the call it held.
- Includes `wardrik` 0.1.0-rc.33.

## 0.1.0-rc.37 (2026-12-11)

- An agent with many tools no longer summarises its history at the start of every turn. Before
  a turn's first model call, compaction counts the history alone.
- A policy's `default: deny` refuses a gated tool that no rule names. Before, it asked a person.
- An agent file's `tools` can name one worker tool, as `workers/lookup`, or several with `*`.
- A fallback model that keeps answering 429, such as one your plan doesn't include, opens its
  breaker and is skipped.
- Includes `wardrik` 0.1.0-rc.32 and `wardrik_gateway` 0.1.0-rc.5.

## 0.1.0-rc.36 (2026-12-11)

- `docs_read` gives the whole page. The tool runner's cap keeps a long page's start and end.
- The CLI reaches a daemon that listens on `::` at `[::1]`. Before, it built the URL
  `http://:::4747` and failed.
- An unknown page under `/web` returns `404 Not Found`. Before, it returned `500` and logged an
  error.
- Updates the locked dependencies: `bandit` 1.16.0, `decimal` 3.2.1, `hpax` 1.1.1 and `websock`
  0.5.4.
- Includes `wardrik` 0.1.0-rc.31 and `wardrik_rest` 0.1.0-rc.8.

## 0.1.0-rc.35 (2026-12-10)

- `wardrik trigger pause` and `wardrik trigger resume`, and `--max-failures` on
  `wardrik trigger set`. `wardrik trigger ls` shows which triggers are paused.
- `wardrik vault setup` finds the secrets a deployment needs and asks for each one nothing holds.
  `wardrik vault import` seals the secrets an env file sets.
- `approval_timeout` in `config.yaml`: calls nobody answered are rejected after 72 hours by
  default.
- An org's ceilings are a `Wardrik.Ceiling`.
- `run_lua` runs scripts from an agent's files and shared trees by path, and they call the
  agent's tools.
- `wardrik doctor` reads agents with triggers.
- Updates the locked dependencies: `phoenix` 1.8.18, `plug` 1.20.5, `ekv` 0.4.10 and
  `mdex_native` 0.3.7.
- Includes `wardrik` 0.1.0-rc.30, `wardrik_lua` 0.1.0-rc.6 and `wardrik_web` 0.1.0-rc.8.

## 0.1.0-rc.34 (2026-12-09)

- `wardrik agents` shows an agent that crashed too often as `crashed`.
- Includes `wardrik` 0.1.0-rc.29 and every extension's newest release.

## 0.1.0-rc.33 (2026-12-09)

- Stores what a tool returned as JSON, so a tool's output can't leave an agent unreadable after
  an upgrade.
- Updates the locked dependencies, including `req_llm` 1.32, `durable_server` 0.1.9 and
  `yaml_elixir` 2.13. `yaml_elixir` 2.13 fixes CVE-2026-140436, where a YAML file with nested
  aliases could exhaust memory.
- Requires `wardrik` 0.1.0-rc.28.

## 0.1.0-rc.32 (2026-12-07)

- An agent that writes a note before a tool call and then answers `NO_REPLY` sends no notice.
  Before, the note and `NO_REPLY` were sent together.
- `GET /v1/agents/:id/definition` has `last_runs`: when each trigger last ran, and how the run
  went.
- Requires `wardrik` 0.1.0-rc.27.

## 0.1.0-rc.31 (2026-12-04)

- `trigger_set`, `trigger_remove`, `instructions_set`, `context_set`, `notify_set` and `describe`
  are verbs a role grants. Each lets a caller change one part of an agent's definition without
  `define`. `wardrik init` grants them to the assistant.
- Requires `wardrik` 0.1.0-rc.26.
- **Upgrading:** `define` no longer lets a caller set or remove triggers. Add `trigger_set` and
  `trigger_remove` to each role in `config.yaml` that grants `define` and changes triggers. See
  [Upgrade and back up](https://docs.wardrik.dev/run/upgrade-and-back-up/).

## 0.1.0-rc.30 (2026-12-03)

- An MCP or REST tool whose name has more than 64 characters, or contains `.`, now works. The
  model sees a shortened name, and approvals, policies and events show the full name. A REST
  operation with a long tool name is no longer left out.
- Updates the locked dependencies, including `req_llm` 1.31, `finch` 0.25, `phoenix` 1.8.17,
  `durable_server` 0.1.8 and `group` 0.3.2.
- Requires `wardrik` 0.1.0-rc.25 and `wardrik_rest` 0.1.0-rc.6.
- **Upgrading:** daemons on this release can't share which agents run where with daemons on an
  earlier release. Stop every daemon of a cluster, then start them all on this release. See
  [Upgrade and back up](https://docs.wardrik.dev/run/upgrade-and-back-up/).

## 0.1.0-rc.29 (2026-12-02)

- When someone replies to a notice in Slack, the agent that sent the notice answers, in a channel
  or a direct message. The reply needs no mention, and this works even when `direct` isn't set.
- The agent `direct` names no longer has to list the channel.
- Errors from operations, sign-ins, REST and the tools are in plain words, without Elixir terms.
- Requires `wardrik` 0.1.0-rc.24, `wardrik_slack` 0.1.0-rc.10, `wardrik_acp` 0.1.0-rc.7,
  `wardrik_lua` 0.1.0-rc.4, `wardrik_research` 0.1.0-rc.4 and `wardrik_rest` 0.1.0-rc.5.

## 0.1.0-rc.28 (2026-11-30)

- `models.gateway.max_concurrency` caps the concurrent calls to each model. A call to a full model
  goes to the next model in `fallbacks` at once, and waits only while no model can take it.
- A call to a provider at its limit goes to the next fallback with room before it waits.
- Requires `wardrik_gateway` 0.1.0-rc.3.

## 0.1.0-rc.27 (2026-11-25)

- Slack threads show each step of a run while the agent works. Set `reasoning: false` on a
  channel to leave the model's reasoning out.
- Slack replies have thumbs up and down buttons. Each press is recorded as `wardrik.run.rated`.
- A channel's `prompts` lists the prompts suggested when a member starts a conversation with the
  app. Wardrik's own are used unless it's set.
- Whoever asked for a run may stop it, such as with Slack's Stop button.
- Slack's Home tab shows a member's agents and the calls waiting for a decision. Update the app's
  manifest from the Slack page of the docs to turn on the agent experience and the Home tab.
- Requires `wardrik` 0.1.0-rc.23 and `wardrik_slack` 0.1.0-rc.9.

## 0.1.0-rc.26 (2026-11-25)

- A finished turn someone asked for, in Slack, the web or the CLI, sends no notice. Finished
  notices come from schedules, webhooks, feeds and other agents' notices.
- An agent notify target takes `conversation`: `{agent: assistant, conversation: reports}`.
- Requires `wardrik` 0.1.0-rc.22.

## 0.1.0-rc.25 (2026-11-24)

- `wardrik init` asks how much agents do without asking (`balanced`, `careful` or
  `hands-off`) as it writes a first `config.yaml`, and writes it as `policies/<answer>.yaml` and
  `defaults.policy`. `--set approvals=NAME` answers it; without a terminal it's `balanced`.
- The assistant `init` writes uses `defaults.policy`, and its check answers `NO_REPLY` when
  nothing needs a person.
- A notify target in `config.yaml` can be an agent, `{agent: NAME}`, found in the notifying
  agent's org.
- Agent files take a webhook's `when`.
- Requires `wardrik` 0.1.0-rc.21.

## 0.1.0-rc.24 (2026-11-19)

- An agent's `display_name` defaults to its name, so notices name it.
- A reply under a notice in Slack goes to the channel's `direct` agent, with the notice quoted.
- `wardrik service install` runs the release `install.sh` installed last.
- Requires `wardrik` 0.1.0-rc.20 and `wardrik_slack` 0.1.0-rc.8.

## 0.1.0-rc.23 (2026-11-19)

- A channel's `direct` names the agent that answers direct messages to the app. With
  `{agent: NAME, per: member}`, each member gets an agent of their own made from it on their
  first message, and `wardrik reload` defines theirs again when it changes. See the docs' Slack
  page.
- A `credential` that names an `oauth` provider signs in with that provider, for MCP servers and
  REST APIs alike.
- `wardrik doctor` finds the notify targets `config.yaml` declares.
- Requires `wardrik` 0.1.0-rc.19 and `wardrik_slack` 0.1.0-rc.7.

## 0.1.0-rc.22 (2026-11-17)

- An MCP server in `config.yaml` with a `credential` may leave out `url` when its credential
  gives each user's URL, as a broker can. `wardrik doctor` says so. See the docs' "Connect
  accounts".
- Requires `wardrik` 0.1.0-rc.18 and `wardrik_rest` 0.1.0-rc.4.

## 0.1.0-rc.21 (2026-11-16)

- The daemon serves its HTTP API as MCP tools at `/mcp`: Wardrik's operations and its own, such
  as `agents_create` and `tokens_create`. Connect Claude Code with a token. See
  `WardrikDaemon.Operations` and the docs' "Manage from an MCP client".
- `wardrik doctor` lists each MCP server's tools. A server at a URL is asked with its headers,
  so a refused key fails the check.
- `broker:` in `config.yaml` gives agents credentials from a service of your own. See the docs'
  "Connect accounts".
- Requires `wardrik` 0.1.0-rc.17, `wardrik_slack` 0.1.0-rc.6, `wardrik_brave` 0.1.0-rc.5,
  `wardrik_rest` 0.1.0-rc.3 and `wardrik_web` 0.1.0-rc.6.

## 0.1.0-rc.20 (2026-11-16)

- The web chat shows the calls waiting for approval across agents, and what the agent does now.
  Requires `wardrik_web` 0.1.0-rc.5.

## 0.1.0-rc.19 (2026-11-16)

- A harness works without `checkouts`. A call that names no checkout works in a scratch
  directory in `worktrees/`.
- The install lines use `https://wardrik.dev/install.sh`.
- Requires `wardrik_acp` 0.1.0-rc.6 and `wardrik_web` 0.1.0-rc.4.

## 0.1.0-rc.18 (2026-11-16)

- `wardrik web [AGENT]` opens the dashboard's chat in the browser, already signed in. The link it
  makes works once, within two minutes; `--print` prints it instead.
- A first install, at a terminal and not as root, goes on to `wardrik init`, which offers to open
  the chat. `WARDRIK_NO_INIT` skips it.
- A dashboard sign-in lasts `web.session_days`, 30 by default, and renews as it's used.
- Requires `wardrik_acp` 0.1.0-rc.5 and `wardrik_web` 0.1.0-rc.3.

## 0.1.0-rc.17 (2026-11-16)

- `wardrik connection connect` checks a device sign-in every 250 ms, not every second.
- Requires `wardrik` 0.1.0-rc.16 and `wardrik_acp` 0.1.0-rc.4.

## 0.1.0-rc.16 (2026-11-15)

- Each judge call is recorded as `wardrik.evaluation.completed`, with its answers and cost, and
  run totals include it. Requires `wardrik` 0.1.0-rc.15.

## 0.1.0-rc.15 (2026-11-14)

- An agent file's `notify.judge` decides which finished turns are sent. See the notifications
  page.
- Policy judges work again. Each judge call had failed, so every judged call asked a person.
- Stopping the daemon closes HTTP connections before agents stop, so open event streams no
  longer log errors.

## 0.1.0-rc.14 (2026-11-14)

- **Upgrading:** this release can't read what an earlier one stored. Empty the store before
  starting it, as the upgrade page shows, and add secrets, apps, servers, connections and tokens
  again. From this release on, upgrades read what earlier releases stored.
- `config.yaml`'s `models.endpoints` names models called at their own `base_url`, each with
  `model`, `base_url` and optionally `key`. An agent's `model` may name one.
- Calls to a model ReqLLM's catalog doesn't list, such as a local one, no longer log a warning
  with a stack trace.
- With `storage: postgres`, the daemon migrates `wardrik_store`'s value column to `jsonb` as it
  starts. The migration fails where the table holds values an earlier release wrote.
- An agent restarted on another node, or after a crash, takes its settings from its definition
  again rather than from what it saved.
- Tokens, agent records and everything else the daemon stores are JSON, each in a versioned
  format. From this release, an upgrade reads everything an earlier release stored. Upgrading to
  it from an earlier release needs an empty store.
- `wardrik connection connect` no longer says a sign-in ended without connecting when it
  finished just as the CLI checked.

## 0.1.0-rc.13 (2026-11-13)

- No owner chain: `WardrikDaemon.Owners.chain/1` and `WardrikDaemon.Owned` are gone. An agent's
  API key is its owner's of the name, else one another owner lets it use, as
  `WardrikDaemon.Authorizer` allows `secret.use` (its org's), else the deployment's with
  `deployment_keys: true`. The authorizer allows using what an owner holds to that owner's
  people alone.
- Notify targets are Wardrik's `notify_targets.*` operations, sent by
  `Wardrik.Notify.OwnedWebhook`. `notify_targets.list` lists the owner's own.
- Connections are Wardrik's `connections.*` operations. The daemon keeps `connections.pair`,
  which pairs a browser sign-in as its callback comes, whoever started it.
- MCP servers are Wardrik's `servers.*` operations. `servers.list` lists the owner's own. An
  agent reaches its owner's server of each name, else its org's, else the deployment's, as
  `WardrikDaemon.Authorizer` allows `mcp_server.use`. A server runs as its reference, as
  `acme%2F%40jon:crm` for a person's.
- OAuth apps are Wardrik's `providers.*` operations. `providers.list` lists the owner's own.
  A person signs in with their own app of a name, else their org's, else the deployment's, as
  `WardrikDaemon.Authorizer` allows `provider.use`. Connected accounts are kept by the app's
  reference, as `acme:linear`, so each is connected again once.
- Secrets are Wardrik's `secrets.*` operations. An owner the daemon doesn't know answers
  `not_found`, from `WardrikDaemon.Authorizer`, where it answered `invalid_request`.
- `wardrik agent files search AGENT WORDS...` lists the files that best answer some words.
- A sign-in an agent asked for, while waiting on it, finishes from the browser like one
  `wardrik connection connect` started: its page shows the code to pair. It showed "Sign-in not
  found" before.
- `wardrik trigger set --at 2026-11-17T09:00` runs a trigger once, then removes it. `trigger set`
  says when the trigger runs next, and `trigger ls` shows `once at`.
- `wardrik doctor` fails for each agent whose saved state the running daemon can't read, and
  says why. `wardrik reload` starts such agents over and says so. `wardrik ls` shows them as
  `unreadable`, `attention` includes them, and `wardrik agent show` gives the reason.
- `rest` in `config.yaml`: HTTP APIs from their Google Discovery documents, each a tool group of
  its name, with sign-in from `oauth` and keys from the vault. Orgs list them as `rest`. Each
  takes `max_schema_bytes` and `argument_headers`. An API's description is a Discovery document
  (`discovery`) or an OpenAPI 3 one in JSON or YAML (`openapi`), and `schemes` adds the schemes
  it doesn't name.

## 0.1.0-rc.12 (2026-11-12)

- Requires `wardrik` 0.1.0-rc.11 and `wardrik_slack` 0.1.0-rc.5.
- Releases are in wardrik-dev/wardrik, tagged `wardrik_daemon-v<version>`. `install.sh` reads
  them there.

## 0.1.0-rc.11 (2026-11-11)

- Requires `wardrik` 0.1.0-rc.10 and `wardrik_brave` 0.1.0-rc.3.
- The assistant `init` writes checks how things run every 6 hours, not each hour, and names the
  five reads it uses in place of `ops/read`. Each check is a model call with its tools.
- `secret_request` says what each purpose is for: `header` for an MCP server's token. The
  assistant asks for a secret before adding what uses it.
- `web_search`'s help names `wardrik vault put BRAVE_API_KEY --for api_key`. A key in the
  environment counts only when `config.yaml` names it.
- `wardrik doctor` says a key sealed in the vault works for `web_search`, which it can't see.
- The assistant says how to change an agent a file declares, and names `wardrik approval approve`.
- The assistant's `observer` role lists the deployment's secrets by name, so it sees a key
  sealed for the deployment before saying one is missing.
- `wardrik agent files ls`, `cat`, `put`, `rm` and `sync` manage an agent's files from the
  command line. `sync AGENT DIR --to skills` writes the files of a directory that differ, and
  with `--delete` deletes those under the prefix that the directory doesn't have.
- The `help` tools answer how Wardrik works and where this deployment keeps things:
  `wardrik_about` for the version, URLs and files, `docs_search` and `docs_read` for the
  documentation, and `wardrik_doctor` for the doctor's checks. See `WardrikDaemon.HelpTools`.
- The `settings` tools list an owner's MCP servers, notify targets, OAuth apps and secret names,
  and add servers, notify targets and OAuth apps once a person approves. `secret_request` hands
  a person the page and command that seal a secret. See `WardrikDaemon.SettingsTools`.
- `wardrik init`'s assistant gets `ops/read`, `settings`, `help` and `web_search`, with a role to
  read its org's runs and settings and add settings, and an `observer` role over the deployment's
  nodes, resource use and audit. Its instructions cover finding out what went wrong, setting
  things up, and questions about Wardrik. Each hour its `check` trigger looks at its workers'
  runs, waiting calls, the doctor's checks and node memory, and proposes what needs a person as a
  call that waits for approval.
- `wardrik doctor` names the tools an older `assistant.md` leaves out.
- A binding in `org: deployment` reaches the deployment's own resources, tokens aside, and may
  name an agent of the deployment's own org.
- `web_search` says how to give it a Brave key while it has none.
- Server's `:capabilities` adds tools to the daemon's own, where it replaced them.

## 0.1.0-rc.10 (2026-11-11)

- Requires `wardrik` 0.1.0-rc.9 and `wardrik_web` 0.1.0-rc.1.
- The daemon serves the web dashboard at `/web`, on the HTTP API's port. `wardrik web` prints a
  sign-in link that works for two minutes. The session lasts 12 hours. `web.enabled: false` turns
  the dashboard off.
- The dashboard shows agents, approvals, the audit, nodes and their resource use, and runs any
  operation. Its settings pages add and remove MCP servers, secrets, notify targets and OAuth
  apps, and connect your accounts. It also shows ceilings, tokens and the configuration.
- `POST /v1/tokens/web` returns a sign-in link for the user the token acts as.

## 0.1.0-rc.9 (2026-11-06)

- Requires `wardrik` 0.1.0-rc.8 and `wardrik_acp` 0.1.0-rc.1.
- `harnesses` in `config.yaml` names coding agents that speak ACP, such as Claude Code. Each is a
  tool of the same name, so an agent file lists `tools: [claude]`. See `WardrikACP`.
- `checkouts` names the git repositories they work in, as a path or `{path, base, fetch}`. New
  work starts from `base` in a worktree in the data directory's `worktrees`. A daily sweep removes
  each worktree whose work is in `base`.
- `orgs.<org>.harnesses` gives a harness to an org. A harness no org lists is the deployment's
  org's.
- `wardrik doctor` checks each harness's command is on `PATH`, and each checkout has its `base`.
- The approval card shows the arguments of the call a person decides on, from the interrupt. For
  a coding agent's request, that is the request's, not the task's. `wardrik approval` shows them
  too.

## 0.1.0-rc.8 (2026-11-06)

- `domains` on a channel maps an email domain to an org: a Slack member whose address is
  `ana@acme.com` acts as `user:acme/@ana`. `members` still maps one member, and wins.

### Breaking

- `unmapped_members` is gone, and with it the `user:slack:T0123/U024BE7LH` users. Map the
  domain instead.
- The Slack app needs the `users:read.email` scope. Add it to the manifest and reinstall.

## 0.1.0-rc.7 (2026-11-05)

- `storage: {s3: ...}` keeps everything in an S3 bucket: AWS, R2, Tigris or MinIO. Nodes don't wait
  for a quorum. `wardrik doctor` checks the endpoint answers.
- `cluster` in `config.yaml` runs several daemons as one: `nodes: [a, b, c]` on one machine, full
  names on several, or `dns` and `size`. `libcluster` connects them. The store on the nodes'
  disks counts its quorum over the cluster, and a node waits for one as it starts. See
  `WardrikDaemon.Cluster`.
- `serve`, `start`, `stop`, `pid`, `logs` and `service` take `--node`. `WARDRIK_NODE` names the
  node, `WARDRIK_DIST_INTERFACE` and `WARDRIK_DIST_EXPOSED` where distribution listens.
- Nodes on one machine share the HTTP API's port: the first to start listens, and another takes it
  over when that one stops.
- Nodes starting together give each agent file one agent, and share one cookie on a fresh install.
- `agents` in `config.yaml` spreads agents across nodes: each new agent, and each a lost node ran,
  starts on the node with the most room under `max_per_node`, `max_memory` and `max_cpu`. Idle
  agents compact their memory after `hibernate_after` seconds. Requires `wardrik` 0.1.0-rc.7.
- Builds on `wardrik_store` 0.1.0-rc.5 and `wardrik_events` 0.1.0-rc.5. Depends on `libcluster` 3.6.
  `mimic` 2.5 for tests.

## 0.1.0-rc.6 (2026-11-04)

- Fixes `trigger rm`, event log trimming and removing OAuth grants failing with
  `:cas_managed_key`. Builds on `wardrik_store` 0.1.0-rc.4.
- Requires `wardrik` 0.1.0-rc.6.
- `wardrik uninstall` removes what install.sh installed. `--purge` also deletes the config, keys
  and store.
- `wardrik init` says when another Wardrik is running here, and how to use it or replace it. When
  the daemon doesn't answer, it shows the end of its log, and it ends with its next steps in a box.

### At a terminal

- `wardrik ask` asks about each call the turn waits on, and goes on once it's decided. Before
  sending, it asks about calls the agent already waits on, since the message waits behind them.
- `wardrik ask` and `wardrik agent follow` show what the turn does on a line that redraws in
  place, `⠋ web_search · 12s`, ending as `✔ 14s · 3 tool calls` or `? waits on you after 6s`.
- `wardrik agent follow` shows what the agent already waits on, and asks about each call.
- `wardrik approval` goes through every call waiting on a person; Enter skips one.
- A command that reaches the daemon ends by saying what waits on you:
  `1 call waits on you: wardrik approval approve triage call_1`.
- `wardrik ask AGENT` with no message opens `$VISUAL` or `$EDITOR` to write it.
- `wardrik vault put` asks for the value, not shown as it's typed.
- `init`, `doctor`, `reload` and `connection connect` show a spinner while they wait. `doctor`
  and `agent ls` use colour, and reasoning is set off by a blank line before and after it.
- Hints name each call: `wardrik approval approve triage call_1`.

## 0.1.0-rc.5 (2026-11-04)

- Fixes every turn failing with `unknown options [:finch_name]`.
- Streamed turns use up to 64 connections per provider host, up from 8.
- Requires `wardrik` 0.1.0-rc.5.

### Breaking

- `config.yaml`'s `models.pool` is gone. Model calls use `ReqLLM`'s own connection pool.

## 0.1.0-rc.4 (2026-11-04)

- Every model call goes through a `WardrikGateway`: a circuit breaker per model, and the fallbacks
  and limits set in `config.yaml`'s `models.gateway`.
- `wardrik trigger set --overlap` takes `settle`.
- A Slack notice for a turn in a thread isn't posted; the thread shows it.
- Requires `wardrik` 0.1.0-rc.4, `wardrik_gateway` 0.1.0-rc.1 and `wardrik_slack` 0.1.0-rc.3.

### Breaking

- `config.yaml`'s `models` holds `prices` (the former `models`), `options` for every model call
  as `ReqLLM` takes them, `pool` for connections per provider host, and `gateway`.

## 0.1.0-rc.3 (2026-11-03)

- Runs on Wardrik 0.1.0-rc.3. A daemon starts beside another on the same store, as in a blue-green
  deploy; each tells of the agents it runs.
- Model calls wait up to five minutes, as Wardrik sets them; the daemon no longer sets req_llm's
  timeouts.

## 0.1.0-rc.2 (2026-11-02)

- `config.yaml` is checked against each library's own options. Errors name the YAML path:
  `config.yaml: oauth.providers.google: unknown options [:colour], valid options are: [...]`.
- New `config.yaml` keys: `deployment_keys`, `allow_private_urls`, `deployment`, `idle_timeout`,
  `retention`, `triggers`; `oauth.client_name`, `oauth.req_options` and a provider's
  `authorization_params`; a channel's `offering`, `deciding`, `req_options`, `members` and
  `unmapped_members`; `notify.retries` and a webhook's `req_options`; an MCP server's `cost`.
- `roles` and `bindings` decide who may do what, in which org, as Kubernetes RBAC does. See
  `WardrikDaemon.Config.Access` and `WardrikDaemon.Authorizer`.
- A channel's `members` maps chat members to users. `unmapped_members: allow` lets the others act
  as `user:<channel>:<workspace>/<member>`. See `WardrikDaemon.ChannelMembers`.
- The daemon mints agent IDs (`agt_` and a ULID) and keeps each agent's org, owner and name.
  `POST /v1/owners/{owner}/agents` makes an agent; `GET /v1/owners/{owner}/agents?name=` finds one.
- The `agent_create` tool makes a worker in the agent's org. `wardrik init` gives it to the
  assistant, with a `workers` role.
- Tokens are the daemon's own: `wardrik token create`, `token ls` and `token revoke`, and
  `/v1/tokens`. See `WardrikDaemon.Tokens`.
- Secrets and ceilings have their own routes: `/v1/owners/{owner}/secrets` and
  `/v1/owners/{owner}/ceilings`. An org's policy budget is shared by its agents. See
  `WardrikDaemon.Keys` and `WardrikDaemon.Ceiling`. Reaching a ceiling emits the telemetry event
  `[:wardrik_daemon, :ceiling, :reached]`, not a `wardrik.ceiling.reached` event in the log.
- Orgs and people add MCP servers, webhooks and OAuth apps while the daemon runs:
  `wardrik server`, `wardrik notify` and `wardrik provider`, and their routes. The nearest of a
  name wins. Their URLs must be `https` at a public address unless `allow_private_urls: true`.
- Your own accounts: `wardrik connection ls`, `connect`, `pair` and `disconnect`, and
  `/v1/connections`. A browser sign-in finishes with the code its page shows. See
  `WardrikDaemon.Pairings`. `DELETE /v1/connections/{provider}` answers `204`, or `404` where
  you hold no such account.
- `connections.list` entries carry `signing_in`. `wardrik connection connect` stops waiting as soon
  as a device sign-in is granted, declined or expired.
- Commands on an agent take `--conversation ID`. `approval ls` shows each call's conversation.
- A channel posts an agent's notices in the workspace its owner added the channel to.
- A reload restarts the daemon when `config.yaml` or `policies/` changed.

### Breaking

- Agent IDs are minted by the daemon. `agent.define` refuses any other ID.
- An agent file's name is its agent's name. It takes `org` and `owner`, not `name` and `user`.
- `config.yaml` and the `wardrik` command name agents by name, as `triage` or `growth/triage`.
  A binding in `"*"` can't name an agent.
- `token create` takes `--subject`, `--groups` and `--expires`.
- `vault put` takes `--for`: `api_key`, `client_secret`, `header` or `signing_secret`.
- `reload` and `agent cancel` take names, not patterns.
- `connection` commands act on your own accounts and take no `--org` or `--user`.
- A browser sign-in's callback page connects nothing. It shows a code to finish the sign-in.
- `workspace.shared`, in `config.yaml` and in agent definitions, names agents as `agent:NAME`,
  exactly, no patterns.
- A user's ID is their owner, as `user:acme/@ana`. Bindings, tokens and a channel's `members`
  refuse other users, `user:admin` aside. `wardrik ls user:` takes the same.
- Removing a secret, MCP server, webhook, OAuth app, connection or token needs the `delete` verb.
  Revoking a token was `revoke`.
- `notify`'s targets go in `notify.targets`. `notify.req_options` is gone; a webhook takes its own.
- `channels.*.approvers`, `channels.*.admins` and `create`, `mcp.*.cwd`, and `oauth.client` and
  `redirect` are gone.
- Agent files are defined as the deployment's admin.
- `WardrikDaemon.Capabilities.all` takes the daemon's store as a second argument.

## 0.1.0-rc.1 (2026-10-30)

- The daemon: Wardrik on the node's disk or in Postgres, the HTTP API, and the channels
  `config.yaml` names.
- `config.yaml`: org, base URL, defaults, models, MCP servers, OAuth providers, channels, notify
  targets, orgs, storage, the vault's keys and where HTTP listens. `${NAME}` reads the environment,
  the env file or the vault.
- Agents from Markdown files in `agents/`, and policies from `policies/`, read again on reload.
  `defaults` apply to every agent.
- `wardrik init`, which sets up the front door: `assistant.md`, an agent that works with the org's
  agents, with a playbook to edit.
- The `wardrik` command over the HTTP API: ask with the answer streamed, agents, approvals,
  triggers, servers, connections, tokens, the vault and the audit.
- `serve`, `start`, `stop`, `logs` and `service install` in the release's script, and
  `wardrik doctor`, which checks what the daemon reads.
- Tools agents may name: `files` over a workspace of their own, `run_lua` in a sealed sandbox,
  `web_search` through Brave, and `deep_research`.
- An installer for Linux, x86_64 or aarch64, checked against `SHA256SUMS`, and an image for
  elsewhere.
