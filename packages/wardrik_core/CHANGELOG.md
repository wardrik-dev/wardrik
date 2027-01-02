# Changelog

## Unreleased

- `Wardrik.Context.put_note/3` shows the model text with the newest message, such as the date. Use a note
  for what can change between turns. A change to `instructions` makes the provider read the whole
  conversation again at the full price, and a note doesn't.
- `Wardrik.Context.read_notes/1` returns the notes that messages show, for code that replaces messages.
- `Wardrik.Context.load_tools/1` puts the tools of a context's capabilities in `tools`.

## 0.1.21 (2026-12-30)

- An agent saves the result of each tool call as the call finishes, unless the tool is `read_only`. After
  a crash, the agent uses the saved results and doesn't run those calls again. Before, each call in the
  round ran again or waited for a person, even if it had finished. The new event
  `[:wardrik_core, :tool_call, :replayed]` reports each result that is used again.
- If an agent stops while it runs a call that a person approved, the agent asks a person about the call
  again after the restart. The call waits with the reason `:in_doubt`, and the agent emits
  `[:wardrik_core, :turn, :stop]`. Before, a crash left the call waiting on its first approval, and the
  agent emitted no event.

## 0.1.20 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next.

## 0.1.19 (2026-12-29)

- Each module's page says what the module is part of, and links to the guide that introduces it.

## 0.1.18 (2026-12-28)

- New `Wardrik.Search`: a behaviour for searching anything, such as the web or a product catalog, and a
  capability that gives agents a search tool with the backend that you choose.

## 0.1.17 (2026-12-28)

- New `Wardrik.Tool.Challenge`: a tool's request that a person type a phrase to confirm its call,
  such as "DO IT!" before a call that deletes data nobody can restore. It works as
  `Wardrik.Tool.Confirmation` does, and its interrupt is `tool_challenge`.
- `WardrikCore.move/3` is reliable on a cluster. It runs the move on the node where the agent
  runs, so it reads the state that node saved as the agent stopped, instead of a copy from before
  the stop. It tries the move again, up to three times, when the target's registry still names the
  agent's last process. If the move fails anyway, an agent that was running starts again on the
  node it ran on, instead of staying stopped. `WardrikCore.Servers.rehome_child/3` does the move.
- `Wardrik.Reason` puts a failed move's reasons into words, such as "Another process still holds
  its name. Try again in a moment.", instead of "It failed for an unknown reason".

- An agent stopped while a run waits on the model, before the run calls a tool, finishes that run
  under the same span when it starts again. Before, the agent queued the run's messages again and
  answered them in a new run, so the first run stayed `running` and a stream that followed it, such
  as an SDK's reply, waited until its own timeout. A run now saves a checkpoint as it starts, so
  the agent comes back `:due` and carries the run on with `[:wardrik_core, :turn, :start]` of kind
  `:recover`.
- `WardrikCore.configure/2` returns `{:error, :not_running}` for an agent that crashes before
  it answers, as when its store drops a read while thousands of agents load at once. Before, the
  call exited.

- An agent stopped while a call that a person let run is running now says that it waits on that
  call again. The agent still asks for the call again when it starts, because the call may have
  run. Before, nothing showed the waiting call: lists showed the agent idle and its new messages
  queued without running. As the agent stops, it emits `[:wardrik_core, :turn, :stop]` with the
  outcome `:park` and the calls it waits on, so the event log records `wardrik.run.interrupted`.
- An agent that starts just after its last process stopped, as when it moves to another node,
  starts. Before, the start could fail while the cluster's registry still named the stopped
  process, with an invalid lock claim, or with `{:error, :noproc}` when the new process stopped
  before the start could watch it. `WardrikCore.Servers` starts durable servers and tries such a start again up to three
  times, with up to 200 milliseconds between tries.
- `WardrikCore.start_agent/2`, `WardrikCore.configure/2` and `WardrikCore.ask/3` wait up to 30
  seconds for the agent, instead of 5. When thousands of sleeping agents wake at once, each one
  can take several seconds to load from the store, and a message to it used to fail with "busy
  starting. Try again." On a node with 2 CPUs, 4,096 streams to sleeping agents at once finished 4
  replies before this change, and 4,070 after it.

## 0.1.16 (2026-12-27)

- `WardrikCore.configure/2` returns `{:error, :timeout}` when the agent doesn't answer within
  5 seconds, as when it is still loading its state from a busy store, instead of exiting.

## 0.1.15 (2026-12-27)

- A tool can ask a person to confirm its call by parking on a `Wardrik.Tool.Confirmation`. If the
  person approves, the call runs again with the same ID, and `Wardrik.Tool.Confirmation.confirmed?/1`
  returns `true`. If the person denies, the call fails with their reason and the tool doesn't run.
- A tool call that didn't run is retried, whatever the tool's annotations say. A tool raises
  `Wardrik.Tool.UnavailableError` to say that its call didn't run because what runs it isn't there
  now. A call resumed or carried on after a restart whose tool isn't offered yet raises it too, and
  the agent lists its tools again before each retry. Before, such a call was answered at once with
  "Unknown tool", and the model might call the tool again under a new idempotency key.

## 0.1.14 (2026-12-27)

- An agent can go to sleep by itself: `:idle_timeout` stops it after it stays idle that long, and
  `:sleep` takes a `WardrikCore.Sleep` that runs first. The defaults keep agents awake, as before.
- An agent that loads by itself and gets no settings asks for them again, after one second and then
  twice as long each time, up to every ten minutes. Before, it waited until something started it,
  even when its settings couldn't be read only for a moment.
- `WardrikCore.list/2` returns the saved keys of one agent and its conversations, reading only that
  agent's keys.
- `WardrikCore.nodes/1` lists only the nodes that are connected now. Before, a node that left the
  cluster stayed in the list for as long as its last heartbeat was cached, so a cluster whose nodes
  change address, such as pods on Kubernetes, listed every address it had ever had.

## 0.1.13 (2026-12-26)

- An agent whose Anthropic model answers with thinking keeps running. Before, the agent crashed as it
  saved the answer, so it restarted and asked the model again.
- Calls to Anthropic models ask Anthropic to cache the prompt, so an agent pays less for the
  instructions, tools and messages that it sends again within five minutes. To turn prompt caching
  off, set `provider_options: [anthropic: [anthropic_prompt_cache: false]]` in `:model_options`.
- A model call measures `cache_read_tokens`, the tokens of the prompt that the provider read from its
  cache. `input_tokens` is the whole prompt for every provider. Before, it left out cached tokens for
  Anthropic models.
- `[:wardrik_core, :step, :stop]` gives `called_model` for a model call, the model that answered.

## 0.1.12 (2026-12-25)

- A reason `Wardrik.Reason.message/1` has no words for gets a key in its message, such as
  `fail_k3m9q2x7v4bnq5r`, and goes to `:telemetry` as `[:wardrik, :reason, :unknown]` with that key.

## 0.1.11 (2026-12-25)

- `Wardrik.Reason.message/1` gives a failed `GenServer.call/3`'s exit the words of why the call
  failed.

## 0.1.10 (2026-12-23)

- A reason with no words is described as "It failed for an unknown reason." Messages that people
  and models read no longer name the product, since a deployment may run under a name of its own.

## 0.1.9 (2026-12-22)

- A message whose metadata has `:call` names a tool call that the agent makes itself. Its turn
  runs the call through the middleware without calling the model, and ends with the result. The
  message is a turn of its own. `Wardrik.Context.direct_call/1` returns the call.

## 0.1.8 (2026-12-22)

- `Wardrik.Runner` runs a workflow's shell steps on a machine. `Wardrik.Runner.Step` is what it
  runs, `Wardrik.Runner.Result` is how a step ended, and `Wardrik.Runner.Script` builds the script
  that sets `$WARDRIK_OUTPUT` and `$WARDRIK_SUMMARY` and reads the outputs.

## 0.1.7 (2026-12-21)

- `ask/3` takes `:context` in the metadata: what your app knows about what the person is doing. The
  model sees it after the message, marked as coming from the app. The message's text, and the
  conversation, keep only what the person wrote.
- A tool call whose arguments don't match the tool's schema fails in plain words, such as "The
  value at /n is invalid: value is not of type integer." Before, the model and the dashboard saw
  the check's findings printed as Elixir data.
- So do arguments that a keyword schema's own check refused, such as a `{:custom, ...}` type:
  "The value at /opts/slug is invalid: must be lowercase letters and dashes." Before, the words
  named the field as an Elixir atom.

## 0.1.6 (2026-12-19)

- `WardrikCore.placements/1` reads the list of saved agents and the running processes, and no
  agent's state. Before, it read and decoded every saved agent's whole state, which took half a
  second for three agents with long histories, and the agent page of the dashboard waited on it.

## 0.1.5 (2026-12-19)

- `[:wardrik_core, :turn, :start]` for a run has `triggers`: the names of the triggers that sent the
  messages the run answers.
- An agent compacts its memory as soon as it has nothing to run: after it loads, after a turn
  ends, and after a parked turn waits for a person. Before, the garbage of loading and of each
  turn stayed in the agent's memory until `hibernate_after` passed.
- An agent's history no longer keeps the model's reasoning one streamed word at a time. The pieces
  of plain reasoning in each answer are joined into one, and a history saved before is joined as
  it's read. A long conversation took about 25 times the space its reasoning needs.
- When a turn ends, its messages lose their reasoning, which the model needs only while the turn
  runs. The `:keep_reasoning` option keeps it in the history and sends it with later model calls.
- A running turn's checkpoint and a parked turn keep only the messages the turn added, not the
  whole conversation again. A state saved by this release can't be read by an earlier release.
- A turn gathers its capabilities' tools again after each round of tool calls. A tool that a call
  adds is offered at the turn's next model call. Before, it was offered from the agent's next turn.

## 0.1.4 (2026-12-17)

- A tool can belong to a `Wardrik.Tool.Group`. With the new capability `Wardrik.ToolGroups`, the tools
  of large groups aren't in a model call until the agent opens them with the `tools_open` tool.

## 0.1.3 (2026-12-16)

- An agent ignores a message with the ID of one of its last 100 messages, and `WardrikCore.ask/3`
  returns `{:error, :already_asked}`. Before, it answered the message again.

## 0.1.2 (2026-12-16)

- An agent that can't start because every node is at its limit of agents says so. Before, the error
  said that Wardrik had no words for the reason.

## 0.1.1 (2026-12-15)

- A model call that the provider rejects as its stream opens isn't retried when a retry can't help,
  such as after a 400. After a 429, the retry waits as long as the provider's `Retry-After` says.
  Before, the rejection was retried like a broken connection.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.

## 0.1.0-rc.23 (2026-12-14)

- A wait on a person is timed again from the clock when the clock jumps, as after the machine
  slept, so it ends on time. Before, it ended late by the time the machine slept. A reloaded
  agent no longer arms a second timer for the same wait.
- `WardrikCore.expires_at/1` returns when an agent stops waiting on a person, or `nil`.
- `Wardrik.Reason` words a model stream that broke by the failure that broke it, such as
  "non-existing domain", where it quoted the failure as an Elixir term before.
- A turn that waits on a person keeps its run when the agent is woken from storage. Cancelling
  it then crashed the agent.

## 0.1.0-rc.22 (2026-12-13)

- `WardrikCore.configure/2` returns `{:error, :not_running}` for an agent that stopped before it
  answered. Before, it exited.

## 0.1.0-rc.21 (2026-12-11)

- `WardrikCore.evaluate/2` puts each question's instructions on its span as the
  `"wardrik.evaluation.questions"` attribute.

## 0.1.0-rc.20 (2026-12-11)

- A turn that comes back waiting after a restart can be interrupted. Before, interrupting it
  crashed, so `agent cancel` failed.
- Every tool's answer is capped before the model reads it: 64 KiB unless the tool sets the
  `:max_result_bytes` annotation. A longer answer keeps its first three quarters and its last
  quarter, and the model is told how many bytes were left out and to call again with narrower
  arguments.
- A cut structured answer no longer carries its whole copy in the message's metadata, so the
  history stores only what the model read.

## 0.1.0-rc.19 (2026-12-10)

- `:approval_timeout` rejects every call still waiting on a person once a turn has waited that
  long, as if a person had rejected it, and the turn goes on. Nothing is approved by waiting.
  `:infinity` by default.
- `WardrikCore.call_tool/2` runs one of the agent's tools from inside another tool. The call goes
  through the agent's middleware, so its policy decides it, and a call that would wait on a
  person fails.
- The model reads a tool's answer as it's kept, so an answer JSON can't hold no longer ends the
  turn.

## 0.1.0-rc.18 (2026-12-09)

- `WardrikCore.fetch_crash/2` says whether an agent crashed too often to be restarted on its own,
  with the kind of its last crash and when it happened.

## 0.1.0-rc.17 (2026-12-09)

- What a tool returned is stored as JSON. Before, an atom key the tool made at runtime was stored
  as an atom, and a later release without that atom read the whole agent as unreadable. Agents
  stored that way load again on this release, with those keys as strings.
- Requires `durable_server` 0.1.9, which fixes a start or rehome that could time out although the
  agent was running.

## 0.1.0-rc.16 (2026-12-03)

- A tool's name can now have more than 64 characters, or characters other than letters, digits,
  `_` and `-`. Model providers refuse such names, so Wardrik sends the model a shortened name from
  `Wardrik.Tool.Name.for_model/1`. When the model calls the tool, Wardrik uses the tool's own name
  again. Before, `Wardrik.Tool.new!/1` raised for such a name.
- Requires `durable_server` 0.1.8, which requires `group` 0.3.2.
- **Upgrading:** nodes on this release can't share which agents run where with nodes on an
  earlier release. Stop every node of a cluster, then start them all on this release.

## 0.1.0-rc.15 (2026-12-02)

- `Wardrik.Reason.message/1` puts a failure reason into plain words. Tool errors, event errors,
  and the retry and judge questions use it, so models and people no longer see Elixir terms.
- A pause reason must carry an `interrupt` and a `message`. A turn that pauses with a reason
  missing either one fails instead. `Wardrik.Credentials.Authorization.new/3` takes both.
- A paused step no longer also writes a failed `step.completed`.

## 0.1.0-rc.14 (2026-11-19)

- A tool that answers a list that isn't content parts, as a REST endpoint returning an array, is
  shown it as JSON. It crashed the turn before.

## 0.1.0-rc.13 (2026-11-17)

- `Wardrik.Credentials.Endpoint` is a credential that also says where to connect: a `url` and
  `headers` beside the token. Return it from `resolve/2` when each person or agent reaches a
  service at an address of its own.

## 0.1.0-rc.12 (2026-11-16)

- `Wardrik.Credentials.Request` carries the `agent` whose tool asks, and the tool `call`, or
  `nil` outside one.
- **Upgrading:** the `Wardrik.Credentials` callback `refused/2` is `report_refusal/2`, and so is
  the function. `WardrikCore.parked/1` is `get_parked/1`, `WardrikCore.saved_key/2` is
  `build_state_key/2`, and in `Wardrik.Context`, `reported` and `unreported` are `add_reported`
  and `drop_reported`.

## 0.1.0-rc.11 (2026-11-16)

- Several Wardrik instances can run on one node, each with its own store. `:prefix` sets where an
  instance keeps its agents; `"wardrik/"` unless set. Stored keys are unchanged.
- Heartbeats are polled with every backend. An EKV store no longer subscribes to them.

## 0.1.0-rc.10 (2026-11-15)

- `WardrikCore.evaluate/2` runs as the step `{:evaluate, model}`, whose stop event carries its
  answers and what it used.
- `Wardrik.Context.reported/2` adds measurements an event of their own already reports. A step's
  stop event leaves them out; budgets and spending still count them.

## 0.1.0-rc.9 (2026-11-14)

- `WardrikCore.evaluate/2` passes `ReqLLM.evaluate/4` only the options it takes. Before, every
  call failed on `stream_idle_timeout`, so policy judges asked a person each time.

## 0.1.0-rc.8 (2026-11-14)

- The modules tools, middleware and extensions are written with are named under `Wardrik`:
  `Wardrik.Tool`, `Wardrik.ToolCall`, `Wardrik.Capability`, `Wardrik.Context`, `Wardrik.Resume`,
  `Wardrik.Middleware`, `Wardrik.Principal`, `Wardrik.Credentials`, `Wardrik.Credentials.Request`,
  `Wardrik.Keys`, `Wardrik.Keys.Request` and `Wardrik.Format`, each in place of its
  `WardrikCore` name. `WardrikCore.Authorization` is `Wardrik.Credentials.Authorization`.
- `:endpoints` names models called at their own `base_url`, such as a local OpenAI-compatible
  server. An agent's `:model` may name one. Its calls take only the key its `key` names, never
  its provider's, and are priced as its model.
- An agent keeps its state as JSON, and keeps how it's configured nowhere. `start_agent/2` and
  `configure/2` give a saved agent its settings again as it loads; `:configure`, a
  `WardrikCore.Configure`, gives them to one that loads by itself, as after a crash.
- A park reason or private value a middleware or capability keeps is a `Wardrik.Format`
  with a `type/0`, listed by its `formats/0`. Parking on anything else raises `ArgumentError`.
- A saved state its formats can't read is kept as it was. `start_agent/2` and `configure/2`
  return `{:error, {:unreadable, reason}}`.

## 0.1.0-rc.7 (2026-11-13)

- A tool's JSON Schema is given to the model without its `pattern`s, which some providers refuse,
  such as `\P{Cc}`. Calls are still checked against the whole schema.
- A message's `:sent_at` metadata, now by default, is shown to the model after its text, as
  `(Sent Thursday 2026-11-12 23:40 UTC.)`, so the model knows the date. The history keeps the
  message as asked.
- `WardrikCore.saved_key/2` returns the key an agent's state is saved under in the backend.

## 0.1.0-rc.6 (2026-11-11)

- `WardrikCore.context/1` returns the context the agent's next turn starts from, to run steps
  of your own through its middleware, outside its conversation.

## 0.1.0-rc.5 (2026-11-11)

- `WardrikCore.running/1` returns the process of each running agent, by key, across the cluster.

## 0.1.0-rc.4 (2026-11-04)

- A failed model call with `Retry-After` in seconds is retried after that delay, up to
  `max_wait`.

### Breaking

- `:model_options` replaces `:model_timeouts`. It takes any `ReqLLM` option and is merged over the
  five-minute timeouts. `WardrikCore.Context.model_options/2` returns a call's options and key.

## 0.1.0-rc.3 (2026-11-03)

### Changed

- A model call waits up to five minutes for an answer, and as long on a stream gone quiet. Set
  `:model_timeouts` on `start_agent/2` to change them.
- `durable_server` is pinned to 0.1.7: `list/1` reads its backend's listing.

### Fixed

- `list/1` reads only keys from the backend, not every agent's state.

## 0.1.0-rc.2 (2026-11-02)

### Breaking

- `start_agent/2` takes an optional `:conversation`. Agents are keyed by
  `{agent_id, conversation}`; `nil` is the main history.
- `list/1` and `placements/1` return those keys. `whereis/2`, `delete/2` and `move/3` take a key,
  or an agent ID alone for its main history.
- Event metadata and `WardrikCore.Context` carry `conversation`.
- `WardrikCore.Credentials` and `WardrikCore.Keys` callbacks take a request struct, then their
  options: `WardrikCore.Credentials.Request` or `WardrikCore.Keys.Request`.
- `c:WardrikCore.Keys.fetch/2` returns `{:ok, key}` or `{:error, reason}`, as the other callbacks
  do. `{:error, :not_found}` says there's none.
- `WardrikCore.evaluate/2` takes the context, then `:model`, `:state` and `:questions`.
- `WardrikCore.move/3` takes the node as `to:`.
- `WardrikCore.Retry.run/3` takes `:transient` and `:announce` by name.

## 0.1.0-rc.1 (2026-10-30)

- Durable agents that run a model and its tools in a loop, kept in any `DurableServer` backend.
  They pick up where they left off after a crash. `WardrikCore.Backends.MemoryStore` keeps them in
  memory for tests.
- Capabilities that hand an agent its tools, and middleware that wraps every turn, model call and
  tool call. Middleware can answer a step, or park it until a person resumes it.
- Tool annotations, like `read_only` and `idempotent`. A call lost in a crash is repeated only if
  its tool is idempotent, and parks as `:in_doubt` otherwise.
- Principals, as in IAM. The turn that answers a message acts on behalf of whoever sent it, and
  each step's span says so as `enduser.id`.
- `WardrikCore.Credentials` and `WardrikCore.Keys`, which give tools and model calls the
  credentials and keys of whoever the agent works for. A credential not yet granted parks the call
  on a `WardrikCore.Authorization`.
- `WardrikCore.subagent/3`, which runs a subagent on its parent's model, middleware and tools.
- `WardrikCore.Event`, which sends each event to `:telemetry` and to the agent's
  `WardrikCore.Events` sink. Text streams as `[:wardrik_core, :message, :delta]`.
- Every turn a trace and every step a span, with what each tool reports it cost.
  `WardrikCore.evaluate` asks an evaluation model questions about a step.
