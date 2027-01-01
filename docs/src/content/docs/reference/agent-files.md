---
title: "Agent files"
description: "Configuration fields for Markdown agent files and JSON agent definitions."
sidebar:
  order: 3
---

Define an agent with YAML configuration and Markdown instructions. The same settings are
available as JSON through the HTTP API.

```markdown
---
description: Watches the incident queue and says what needs an engineer.
model: anthropic:claude-sonnet-5
tools: [web_search, linear/*]
policy: careful
---
You watch the incident queue. Summarise anything new, and say which
issues need an engineer.
```

- An agent file is `agents/NAME.md` in the [config directory](/reference/config/#directories). The file name is the agent's name.
- The YAML frontmatter configures the agent. The Markdown body becomes its `instructions` (system prompt).
- `wardrik reload` rereads `agents/`. A new definition applies from the agent's next turn.
- If a file fails to parse, the agent keeps its last definition and the error is logged. `wardrik doctor` checks every file.
- Deleting a file removes its agent on the next reload.
- You can't change or forget a file's agent through the HTTP API or the dashboard, because the
  next reload would overwrite the change. A request that changes the agent returns `409`. To
  change the agent, edit its file and run `wardrik reload`.
- Through the API and the dashboard, you can still send the agent messages, approve its calls,
  stop it, and change its triggers. The agent can set its own triggers too. The next reload sets
  the agent's triggers back to those in its file.
- To manage the agent through the API instead, delete its file and run `wardrik reload`, which
  removes the agent. Then create the agent again with the API or the dashboard. The new agent
  has a new ID.
- The audit records each change that a reload makes to an agent, with the agent's file in
  `assumed_by`. For example, `declaration:agents/triage.md`.
- Omitted keys default to `config.yaml`'s [`defaults`](/reference/config/#defaults).

## Keys

| Key | Description |
| --- | --- |
| `org` | the deployment's `org` or one in `orgs`; default: the owner's org (files only) |
| `owner` | the org, or a user in it, such as `"@jon"` or `acme/@jon`; default: the org (files only) |
| `display_name` | display name; default: the name |
| `description` | a short description |
| `instructions` | the system prompt; the Markdown body |
| `base` | built-in instructions that come before the body, kept up to date by each release: `assistant`, the [assistant's](/build/assistant/#assistant-configuration) (files only) |
| `model` | the model in the form `provider:model`, or the name of one of `config.yaml`'s [`models.endpoints`](/reference/config/#models) |
| [`tools`](#tools) | the tools it can call |
| `timezone` | the IANA time zone the agent works in, such as `America/Los_Angeles`; default: the deployment's `timezone`. Each turn tells the agent today's date in this zone, and its triggers without a `timezone` read their times in it |
| `keep_reasoning` | whether the history keeps the model's reasoning after each turn; default `false`, so a finished turn's reasoning is removed |
| `tools_on_demand` | whether it opens [large groups of tools](/build/mcp/#servers-with-many-tools) when it needs them; default `true` |
| [`workspace`](#workspace) | other agents' workspaces to mount |
| [`context`](#context) | files loaded into every turn |
| [`policy`](#policy) | a policy name, or inline rules |
| `timeout` | the longest a turn may run, in seconds; a longer turn fails with `run.deadline_exceeded`; default: none |
| `approval_timeout` | the seconds a turn waits for a person to answer before its pending calls are rejected, or `infinity`; default: the server's `approval_timeout` |
| `idle_timeout` | the seconds an agent stays idle before it sleeps, or `infinity`; default `900` |
| `max_iterations` | the most rounds of tool calls in one turn, or `infinity`; a turn that needs more fails; default `25` |
| [`retries`](#retries) | retry settings for failed model calls |
| [`model_options`](#model_options) | sampling and timeouts for its model calls |
| [`compaction`](#compaction) | when older history is summarised, or `false` |
| `knowledge` | whether it gets [shared knowledge](/concepts/knowledge/); default `true` |
| [`digest`](#digest) | whether it writes a digest of each conversation before it sleeps; default `true` |
| [`triggers`](#triggers) | scheduled, one-off, feed and webhook messages |
| [`notify`](#notify) | notice targets for paused, failed or finished turns |
| `channels` | the [`channels`](/reference/config/#channels) it's available in, such as `[slack]` |

Over HTTP, [`PUT /v1/agents/{agent}`](/reference/http-api/#define-an-agent) takes the same keys as JSON,
except `org` and `owner`.

## tools

```yaml
tools: [web_search, files, github/*, agents/*]
```

| Entry | Tools |
| --- | --- |
| `web_search` | searches the web, with [`services.web_search`](/reference/config/#services) if the deployment has it. Without that service, it needs a Brave Search API key, sealed with `wardrik vault put BRAVE_API_KEY --for api_key` or set as [`brave.api_key`](/reference/config/#keys). A key in the environment works only through `brave.api_key`. Without a key, the tool tells the model how to add one |
| `deep_research` | researches a topic with several subagents |
| `run_lua` | runs Lua in a sandbox. The Lua code can call the agent's other tools, and can run a script from the agent's files by path. See [Skills](/build/skills/) |
| `agent_create` | creates another agent, owned by whoever this agent works for: a person's agent makes agents of their own |
| `org_agent_create` | creates another agent for the whole organization. It works for no one, so on a schedule it uses only what the organization shares |
| `files` | `read_file`, `write_file`, `edit_file`, `list_files`, `search_files`, `search_memory` and `delete_file`, on the agent's workspace and mounts |
| `NAME/*` | every tool of the MCP server `NAME` |
| `COMPUTER` | the tools of the [computer](/build/computers/) with that name, such as `app__run` |
| `API` | the tools of the [HTTP API](/build/apis/) with that name, such as `github__issues_list` |
| `servers/*` | every tool of every MCP server the agent's owner added |
| `workers/*` | every tool that connected [tool workers](/build/tool-workers/) serve to the agent |
| `workers/NAME` | the tool `NAME` that connected tool workers serve to the agent. `NAME` can contain `*`, such as `workers/ship_*` |
| `self/*` | `self_read`, `self_definition_read`, `self_schedule`, `self_trigger_set`, `self_trigger_remove` |
| `agents/*` | `agents_list`, `conversations_list`, `agent_read`, `agent_definition_read`, `agent_ask`, `agent_define`, `agent_schedule`, `agent_trigger_set`, `agent_trigger_remove` |
| `ops/read` | a tool for every operation that only reads, named after the operation: `agent_runs`, `agent_timeline`, `agent_calls`, `agent_resolved`, `agent_runtime`, `interrupts_list`, `audit_list`, `deployment_nodes`, `deployment_runtime` and the rest |
| `ops/ID` | one operation, such as `ops/agent.runs` or `ops/agent.stop`. No tool can approve or deny a call |
| `settings` | `settings_list`, `server_save`, `notify_target_save`, `oauth_app_save`, `computer_save`, `api_save`, `channel_save`, `server_remove`, `notify_target_remove`, `oauth_app_remove`, `computer_remove`, `api_remove`, `channel_remove`, `config_read`, `config_save`, `secret_request` |
| `help` | `wardrik_about`, `wardrik_doctor`, `docs_search`, `docs_read` |
| `assistant` | the tools of the [assistant](/build/assistant/#assistant-configuration): `self/*`, `agents/*`, `agent_create`, `org_agent_create`, the `ops/` operations it runs the deployment with, `settings`, `help`, `files`, `web_search` and `run_lua`. Each release can add to it |
| `*` | all of the above but `ops/` and `assistant` |

- A server that isn't added yet has no tools. [`GET .../definition`](/reference/http-api/#read-a-definition) lists it as `missing`.
- In `self/*`, `agents/*`, `ops/` and `settings`, reads have no default approval requirement.
  Changes need approval unless explicitly allowed. Policy rules still apply to both.
- Each of these tools acts with the agent's own [bindings](/run/orgs/#roles-and-bindings).
- `secret_request` never sees a secret's value. The dashboard's chat shows the person a form for
  the value, and the agent gets a message once the person saves it. The tool also returns the
  dashboard page and the command that seal the secret, for people who write from somewhere else.
- A created agent inherits the policy of the agent that created it.

## workspace

```yaml
tools: [files]
workspace:
  shared:
    team: agent:runbooks                   # the runbooks agent's workspace, at shared/team/
    notes: {agent: agent:notes, mode: read}
```

- Each entry is `agent:NAME` for an agent in the same org, or a map of `agent` and `mode` (`read` or `write`).
- Each entry's workspace is mounted at `shared/<name>/`.
- Only mounts allowed by `config.yaml`'s [`workspace.shared`](/reference/config/#workspace) succeed.
  `mode: read` mounts a writable share read-only.
- Over HTTP, entries are agent IDs.

## context

```yaml
context: [MEMORY.md, shared/team/CONVENTIONS.md]
```

```yaml
context:
  files: [SOUL.md, MEMORY.md]
  max_bytes: 65536
```

- An agent loads up to 20 files, from its workspace or a mount. It needs `files` in `tools`.
- The files load up to 16 KB in total, or up to `max_bytes` (1,024 to 262,144).

## policy

```yaml
policy: careful                  # policies/careful.yaml
```

```yaml
policy:
  ask: [github/*]
  deny: [shell/*]
```

See [Policies](/reference/policies/).

## retries

```yaml
retries: {attempts: 6, max_wait: 60, on_exhausted: ask}
```

| Key | Default | Description |
| --- | --- | --- |
| `attempts` | `6` | retries after the first attempt; `0` disables retries |
| `max_wait` | `60` | maximum backoff between retries, in seconds |
| `on_exhausted` | `ask` | `ask` for approval to retry, or `fail` the turn |

- Backoff is exponential with jitter, starting under one second. A provider's `Retry-After`, in
  seconds, sets the wait instead, up to `max_wait`.
- A 4xx response other than 408, 425 and 429 isn't retried.

## model_options

```yaml
model_options: {temperature: 0.2, max_tokens: 4000, receive_timeout: 600}
```

| Key | Default | Description |
| --- | --- | --- |
| `temperature` | the model's | sampling temperature |
| `top_p` | the model's | nucleus sampling probability |
| `max_tokens` | the model's | maximum output tokens per response |
| `reasoning_effort` | the model's | `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` or `default` |
| `receive_timeout` | `300` | seconds a model call waits for an answer |
| `stream_idle_timeout` | `300` | maximum seconds between streamed responses |
| `total_timeout` | none | maximum total duration of a model call, in seconds |

- These merge over [`models.options`](/reference/config/#models) in `config.yaml`.
- No other key is accepted. Only the operator sets options such as `base_url`, in `config.yaml`,
  because each model call carries the deployment's API key.

## compaction

```yaml
compaction:
  at: 0.5
  keep: 0.15
  model: anthropic:claude-haiku-4-5
  model_options: {reasoning_effort: low}
```

| Key | Default | Description |
| --- | --- | --- |
| `at` | `0.5` | fraction of the context window that triggers a summary |
| `keep` | `0.15` | fraction of the window kept verbatim |
| `window` | the model catalog's window, up to `200000`; `128000` for a model the catalog doesn't list | the context window in tokens |
| `model` | the agent's model | the model that writes the summary, such as a faster or cheaper one |
| `model_options` | the agent's | options for the summary's model call, with the same keys as [`model_options`](#model_options). They merge over the agent's |

- Wardrik checks before each model call whether to compact. It uses the token count that the
  last model call reported.
- Instructions and tools count towards `at`, but a summary can't shorten them. Wardrik skips the
  summary while the history it would replace is no longer than `keep`. Once the prompt fills 90% of
  the window, Wardrik writes the summary however short that history is.
- The summary's `model` receives the agent's instructions, tools and older history. Its provider
  needs an API key.
- If the provider rejects a prompt as too long, Wardrik summarises the history and calls the model
  once more.
- If the summary fails, the agent carries on with its full history, and Wardrik tries again before
  the next model call.
- When the older history is too long for one summary, Wardrik summarises it in pieces.
- The person's latest message is always kept word for word.
- Each summary is a model call, and counts towards the agent's budget.
- When the model catalog lists a window above 200,000 tokens, Wardrik uses 200,000, because
  providers often accept less than the catalog lists. Set `window` to use more.
- Set compaction for every agent with [`defaults`](/reference/config/#defaults), such as
  `defaults: {compaction: {at: 0.4}}`. An agent's own `compaction` replaces the default whole.

## digest

```yaml
digest: false
```

- Digests are on by default. The agent writes a digest of each conversation before it sleeps, after
  `idle_timeout`. Only the same person's private conversations find the digest of a private
  conversation. See [Digests](/concepts/files-and-memory/#digests).
- A digest needs the `files` tool. Without `files`, the agent writes no digest.
- Each digest is a model call, and counts towards the agent's budget.

## triggers

```yaml
triggers:
  - name: sweep
    every: "*/30 * * * *"
    prompt: Check the incident queue.
  - name: launch
    at: "2026-11-17T09:00"
    timezone: America/Los_Angeles
    prompt: Publish the post in drafts/launch.md.
  - name: rivals
    every: 1h
    feed: https://rivalco.example/changelog.rss
    prompt: What changed at our competitors?
  - name: issues
    webhook: {secret: "${ISSUES_HOOK_SECRET}"}
    prompt: An event is below. Triage it.
```

| Key | Default | Description |
| --- | --- | --- |
| `name` | `trigger-1`, `trigger-2`... | the trigger's name |
| `every` | | a cron expression, or an interval such as `30m` |
| `at` | | instead of `every`: a time to run once, such as `2026-11-17T09:00`; removed after it runs |
| `timezone` | the agent's `timezone` | the IANA time zone for `every` or `at` |
| `prompt` | | the message sent to the agent |
| `prompt_file` | | instead of `prompt`, a workspace file to read the message from |
| `overlap` | `skip` | what a run does while the agent is busy: `skip`, `queue` or `settle`; `at` and webhook triggers default to `queue`. `skip` leaves a turn that waits on a person waiting until someone answers or `approval_timeout` passes |
| `missed` | `run_once` | after runs were missed while the daemon was down: `run_once` runs the trigger once, `skip` drops the missed runs |
| `jitter` | `0` | the maximum random delay before a run, in seconds |
| `history` | `keep` | what each run sees: `keep` sends each run to the agent's main conversation, with its history; `clear` starts each run in a new conversation with no history. See [start each run with no history](/build/triggers/#start-each-run-with-no-history) |
| `max_failures` | | pauses the trigger after this many failed runs in a row; see [pause a trigger](/build/triggers/#pause-a-trigger) |
| `feed` | | RSS or Atom URLs; the trigger sends a message only when a feed has new entries |
| `webhook` | | instead of `every`: `secret`, `verify` (`shared`, `standard` or `hmac`), `header` and `prefix` for [`hmac`](/build/triggers/#check-an-hmac-signature), and `when`, an [expression](/reference/expressions/) on the request body that must be true for the agent to receive the request |

A webhook trigger receives requests at [`POST /v1/hooks/{agent}/{trigger}`](/reference/http-api/#deliver-a-webhook).

## notify

```yaml
notify: ops
notify: [ops, "slack:#updates"]
notify: {to: [ops], on: [parked, failed, finished]}
notify:
  - {to: [ops], on: [parked, failed]}
  - {to: [assistant], on: [finished]}
```

- A target is a name from `config.yaml`'s [`notify`](/reference/config/#notify), a webhook added for the owner, or a room as `channel:room`.
- `on` defaults to `[parked, failed]`.
- A list of routes sends each route's events to its own targets. A target in two routes receives each notice once.

```yaml
notify:
  to: [ops]
  on: [parked, failed, finished]
  judge: {question: "Would the owner want to hear this now?", send: 0.7}
```

| `judge` key | Default | Meaning |
| --- | --- | --- |
| `question` | | a yes-or-no question about a finished turn's answer |
| `send` | `0.5` | send the answer at or above this probability of yes |
| `model` | `typesafe:jev-latest` | the judge model |

See [Notifications › Judge finished turns](/build/notices/#judge-finished-turns).
