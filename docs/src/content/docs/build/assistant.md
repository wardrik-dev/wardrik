---
title: The assistant
description: "Use the built-in assistant to create and manage agents, answer questions about Wardrik, and check how things run."
sidebar:
  order: 0.5
---

`wardrik init` creates an agent named `assistant`. Describe a task, and the assistant sets up the
work and reports what it did. Calls that its [policy](/concepts/policy/#presets) asks about wait
for your approval.

```sh
wardrik ask assistant "Tell me when https://github.blog/changelog/feed/ has a new post"
```

```text
I'll set up a watcher on that feed. Plan:

• Create an agent named changelog-watch to check the feed every 30 minutes.
• Save a summary of new posts. Checks with no new entries make no model call.
• Retrieve the saved summaries when you ask.

Waiting on a person for 1 call:
  ? agent_create  call_8d2ebbfe28aa4ee1a269dee2
```

Under the `careful` policy, creating the agent waits for your approval. Under `balanced` and
`hands-off`, the assistant creates it at once.

```sh
wardrik approval approve assistant call_8d2ebbfe28aa4ee1a269dee2
wardrik approval deny assistant call_8d2ebbfe28aa4ee1a269dee2 --reason "Once an hour is enough."
```

When you deny a call, the assistant receives your reason and proposes again.

## Inspect created agents

Created agents appear alongside your other agents:

```sh
wardrik ls                              # each agent, and what it's doing
wardrik trigger ls changelog-watch    # its triggers, and when each runs
wardrik agent history changelog-watch # what it found
```

Ask the assistant to list, change, or stop its tasks.

## Ask it questions

Ask how Wardrik works or where something is. The assistant answers from this documentation and
from the deployment itself, and links the page it used:

```sh
wardrik ask assistant "Where is the config file?"
wardrik ask assistant "What are triggers?"
wardrik ask assistant "Why did changelog-watch stop?"
```

- `wardrik_about` gives this deployment's version, URLs, and where its config, agent files, env
  file, keys, store and logs are.
- `docs_search` and `docs_read` read these pages.
- `wardrik_doctor` runs the checks `wardrik doctor` runs.
- To find out why an agent failed, the assistant reads the agent's runs and timeline, the
  policies, servers and channels the agent receives from its owner, and the calls waiting for a
  person.

## Set things up

Ask the assistant to add or change an MCP server, a notify target, an OAuth app, a computer, an HTTP API or a chat app. Each change
waits for your approval. The assistant never sees or sets a secret's value. Instead, it gives you the
dashboard page and the command that seal the secret:

```text
Seal GITHUB_TOKEN at http://127.0.0.1:4747/web/secrets?owner=acme, or run:
wardrik vault put GITHUB_TOKEN --for header --org acme
```

The assistant also changes the deployment's [settings](/run/dashboard/#change-settings): limits,
model endpoints, the defaults for agents, orgs, which workspaces agents share, and where shared
files are kept. It sets model prices, reloads `config.yaml` and moves agents between nodes. The
assistant's policy makes each change wait for your approval. A setting that `config.yaml` sets wins
over a saved one.

A secret is read only for its purpose: `header` for an MCP server's token, `api_key` for a model's
or tool's key, `client_secret` for an OAuth app, `signing_secret` for signing notices. The
assistant asks for a secret before it adds the server, target or app that uses it.

The assistant removes policies, servers, notify targets, OAuth apps, computers, APIs and chat apps,
and stops, clears and forgets the org's agents, each once you approve it. A `config.yaml` that an
earlier `init` wrote declares its own `workers` and `maintainer` roles, which don't let it remove
settings or save policies. Remove those roles to use the built-in ones.
[The upgrade to 0.1.15](/run/upgrade-and-back-up/#to-0115-built-in-roles-policies-and-tools)
says how.

## Limits in plain words

Tell the assistant a limit in plain words, such as "ask me before it emails a customer" or "at
most $2 a day". The assistant writes a [policy](/reference/policies/) for the workers the limit is
about, checks it, and replays it against a worker's recent calls to say what it would have held.
Saving the policy and giving it to the workers each wait for your approval.

To take a limit back, tell the assistant, for example "never mind, don't ask me about that". The
assistant saves the policy again without the rule, which also waits for your approval.

A worker's policy only adds rules to the assistant's policy: a worker can ask or refuse more often,
but can never run a call that the assistant's policy asks about. To let such a call through, change
that policy yourself, in the [dashboard](/run/dashboard/) or in its file. The assistant can't
remove a policy.

## The check

Every 6 hours, its `check` trigger looks at its workers' runs, the calls waiting on a person, the
doctor's checks and each node's memory. The assistant fixes what its tools can fix and reports
what needs your attention. When nothing does, it answers `NO_REPLY`, which sends
[no notice](/build/notices/#answer-nothing).
Each check is a model call with the assistant's tools, often tens of thousands of tokens. Remove
the trigger to stop it, or change `every`.

## Assistant configuration

```markdown title="~/.config/wardrik/agents/assistant.md"
---
description: "Turns what people ask for into work that runs."
base: assistant
tools: [assistant]
context: [MEMORY.md]
idle_timeout: infinity
triggers:
  - name: check
    every: 6h
    prompt: >-
      Check how things run: ...
---
```

- `base: assistant` gives the assistant the release's built-in instructions: how it turns what
  people ask for into workers, and a playbook of the shapes of work that run well. An upgrade gives
  the assistant the new instructions without an edit to this file. The file's body follows them.

- `assistant` stands for every tool below. The list belongs to the release, so an upgrade gives the
  assistant each new tool without an edit to this file. To choose the tools yourself, list them in
  place of `assistant`.
- `agents/*` reads, messages and redefines the org's agents.
- `agent_create` creates a worker that belongs to whoever the assistant works for. When the
  assistant is a person's own, the worker is that person's: it's private to them, and it works for
  them, also on a schedule, with their own accounts. `org_agent_create` creates a worker for the
  whole org. The assistant uses it only when someone asks for an agent for their team or org, and
  it always asks a person first.
- `ops/agent.runs`, `ops/agent.timeline`, `ops/agent.resolved`, `ops/interrupts.list` and
  `ops/deployment.runtime` read runs, timelines, what an agent gets, waiting calls and each node's
  resource use.
- `ops/agent.trigger_pause` and `ops/agent.trigger_resume` pause and resume a worker's triggers.
- `ops/agent.stop`, `ops/agent.cancel`, `ops/agent.clear`, `ops/agent.forget` and `ops/agent.move`
  stop a worker, cancel its run, clear its history, remove it, and move it to another node.
- `ops/prices.list`, `ops/prices.put` and `ops/prices.remove` read and set model prices.
  `ops/deployment.reload` reloads `config.yaml`. `ops/audit.list` reads the audit.
- `ops/connections.list`, `ops/connections.connect` and `ops/connections.disconnect` read, start
  and end the sign-ins of the accounts that agents use.
- `ops/policies.list`, `ops/policies.check`, `ops/policies.put`, `ops/agent.policy_replay` and
  `ops/policies.remove` turn limits you state in plain words into policies for its workers. See
  [Limits in plain words](#limits-in-plain-words).
- With `ops/workflows.list`, `ops/workflows.get`, `ops/workflows.check`, `ops/workflows.put`,
  `ops/workflows.remove` and `ops/workflows.run`, the assistant writes, changes, explains and
  starts workflows. With `ops/workflow_runs.list`, `ops/workflow_runs.get`,
  `ops/workflow_runs.cancel` and `ops/workflow_runs.rerun`, it follows, cancels and reruns their
  runs. With `ops/workflow_runs.stats`, it reads how the last runs went, to find the jobs and
  steps that fail, take long or cost the most. See [Run workflows](/build/workflows/).
- `ops/knowledge.list` and `ops/knowledge.put` write what every agent should know. See
  [Shared knowledge](/concepts/knowledge/).
- `settings` lists and saves MCP servers, notify targets, OAuth apps, computers, APIs, channels and the deployment's
  settings, and asks you to seal secrets. `help` answers from these docs and the deployment's own files.
- No `policy`: it uses `defaults.policy` from `config.yaml`, the answer to `init`'s question.
- `files` gives it a workspace. `MEMORY.md` is loaded into every turn.
- No `model`: it uses `defaults` from `config.yaml`.
- Agents it creates inherit its policy and budget.
- The assistant opens its `ops/` tools and its `settings` tools when it needs them, so their
  definitions aren't sent with every model call. See
  [Servers with many tools](/build/mcp/#servers-with-many-tools).
- `web_search` needs a Brave Search API key, sealed with
  `wardrik vault put BRAVE_API_KEY --for api_key`, or [a search service](/build/web-search/) of your
  own. Without either, the assistant explains how to add a key.

`init` also binds the assistant to two built-in roles. `workers` lets it act on the org's agents
and settings, and `maintainer` lets it run the deployment. Both let it list secrets by name:

```yaml title="~/.config/wardrik/config.yaml"
bindings:
  - {org: acme, role: workers, subjects: [agent:assistant]}
  - {org: deployment, role: maintainer, subjects: [agent:assistant]}
```

Like the tools, the roles belong to the release. To narrow either one, declare a role with the same
name under `roles`, and yours replaces it.

See [Organizations, roles, and tokens](/run/orgs/).

## Customize the assistant

- The body adds to the built-in instructions. Write what the assistant should know about your
  people or how it should work for them, then run `wardrik reload`. `init` never overwrites the
  file.
- `wardrik init --instructions FILE` writes the text of `FILE` into the body.
- To change the built-in instructions themselves, remove `base` and write the whole instructions in
  the body. The assistant then keeps them through upgrades.
- Add `channels: [slack]` to use it from [Slack](/build/slack/).
- After the assistant reads [untrusted content](/concepts/outside-content/), each change waits
  for your approval unless the policy's `allow_after` allows it. `balanced` allows the worker
  tools this way.
