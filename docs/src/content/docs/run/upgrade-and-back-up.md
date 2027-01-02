---
title: Upgrade and back up
description: "Upgrade Wardrik, roll back a release, and back up configuration, state, and encryption keys."
sidebar:
  order: 8
---

## Upgrade

[Back up](#back-up) first. Then install the release, restart the daemon, and check the running version:

```sh
curl -fsSL https://wardrik.tech/install.sh | sh
wardrik restart
wardrik version
```

- Without `WARDRIK_VERSION`, it installs the latest release, including pre-releases.
- The new release installs next to the old one. The running daemon continues using the previous release until restarted.
- To roll back, run the script with `WARDRIK_VERSION` set to the previous release, and restart.
- If `wardrik service install` ran on 0.1.0-rc.23 or earlier, the service keeps running that
  release. Run `wardrik service install` once so the service runs the newest release.

With Homebrew, upgrade the formula and restart the service:

```sh
brew upgrade wardrik
brew services restart wardrik
```

In Docker, start a new container with the same volumes:

```sh
docker pull ghcr.io/wardrik-dev/wardrik:0.1.58
docker rm -f wardrik
docker run -d --name wardrik -p 127.0.0.1:4747:4747 \
  -v wardrik-config:/config -v wardrik:/data ghcr.io/wardrik-dev/wardrik:0.1.58
```

A release reads everything that 0.1.0-rc.14 or a later release stored. Upgrading from those
releases doesn't require emptying the store. The one exception is in
[To 0.1.8](#to-018-the-knowledge-option-and-what-people-own).

## What a release can change

Wardrik is at 0.1. A release can still change `config.yaml`, agent files, the CLI and the HTTP API.

- **What Wardrik stored:** each release is tested against data that earlier releases wrote, from
  0.1.0-rc.14 on. You don't export or convert the store to upgrade, apart from the exception in
  [To 0.1.8](#to-018-the-knowledge-option-and-what-people-own).
- **Your configuration and your code:** when a release needs you to change something, its line in
  the [changelog](https://github.com/wardrik-dev/wardrik/blob/main/packages/wardrik_daemon/CHANGELOG.md)
  starts with **Breaking:**, and this page has a section that says what to change. The changelog
  lists every change. [VERSIONING.md](https://github.com/wardrik-dev/wardrik/blob/main/VERSIONING.md)
  describes what a release promises.
- **Releases:** small releases come out often. You can skip releases, and take the steps between
  yours and the new one together.
- **In production:** name an exact version, such as the image tag `0.1.58`, and upgrade when you choose to.

## Steps for some releases

Some upgrades need a step of their own. Follow each one between your release and the new one.

### To the Elixir package `wardrik` 0.1.42: each runtime in an app needs its own scope

This step is only for Elixir apps that run more than one runtime in one VM. The daemon runs one runtime,
so you need no step for the daemon.

Two runtimes in one VM can no longer use the same store and scope. Before, both started, and each took
the other's agents and triggers. Now the second one raises `ArgumentError` when it starts. A second
`Wardrik.Store.Ecto` store with a different `:url` raises `ArgumentError` too. Before, it used the first
store's database.

1. Choose the runtime that keeps the stored data, and leave its store as it is. A scope hides what was
   stored without it.
2. Give every other runtime a scope of the same store, such as
   `store: Wardrik.Store.scope(store, "ops")`. Define the agents of that runtime again.
3. If your runtimes had different `:url`s, give each store a `:repo` of your app instead. The data of
   every runtime is in the database of the runtime that started first.

### To 0.1.56: digests of private conversations stay private

The [digest](/concepts/files-and-memory/#digests) of a private conversation is now found only in the
same person's private conversations. Before, digests were files in the agent's workspace, so an agent
that several people talked to could bring up one person's private conversation with another.

The daemon moves the digests when it starts, and deletes the digests of conversations that no longer
exist. In a cluster, the move finishes when the last node runs the new release. You need these steps
only if something reads a digest by its path:

1. In your agents' instructions, replace `digests/ID.md` with `digests/shared/ID.md` or
   `digests/private/ID.md`, and `digests/agent.md` with `digests/shared/@main.md`. Instructions that
   say to run `search_memory` need no change.
2. If an app or a script reads digests with `wardrik agent files` or the HTTP API, read the
   conversation instead. Digests are no longer among an agent's files.

The upgrade can't take back what an agent already told someone. If an agent brought up one person's
private conversation with another person, that other conversation and its digest still hold it. To
remove it, clear the other conversation with `wardrik agent clear AGENT --conversation ID`.

If you roll back, the earlier release doesn't find the moved digests, and writes new ones to the
workspace. The daemon moves those when you upgrade again.

### To the TypeScript SDK 0.1.33, the Python SDK 0.1.5 and the Ruby SDK 0.1.3: a timeline reads one page

`agent.timeline()` now reads the newest 20 items of a conversation, oldest first, and not the whole
conversation. `streamTimeline` in TypeScript, `stream_timeline` in Python, `loadUIMessages` in
TypeScript and `load_ui_messages` in Python start from the same page. Reading one page keeps a
long conversation fast to load. A page's `more` is `true` when the conversation has older items.

If your app shows the newest messages and loads older ones when the person scrolls up, you need no
step. To load older items, pass the ID of the page's first item as `before`.

If your app needs every item of a conversation, read every page:

1. Replace the call to `timeline` with a loop over `eachTimelinePage` in TypeScript,
   `each_timeline_page` in Python or `each_timeline_page` in Ruby. The loop yields the newest page
   first.
2. Put the pages back in order, oldest first, before you use their items.

```ts title="TypeScript"
const pages = [];
for await (const page of agent.eachTimelinePage({ limit: 100 })) pages.unshift(page);
const items = pages.flatMap((page) => page.items);
```

```python title="Python"
pages = list(agent.each_timeline_page(limit=100))
items = [item for page in reversed(pages) for item in page["items"]]
```

```ruby title="Ruby"
pages = agent.each_timeline_page(limit: 100).to_a
items = pages.reverse.flat_map(&:items)
```

To read a different number of items in each page, pass `limit`, such as `agent.timeline({ limit: 50 })`.

### To 0.1.41: tool workers are trusted

A tool worker's results are now trusted by default. Before, every result labelled the conversation
as having read [untrusted content](/concepts/outside-content/), so each gated call after it asked a
person even when `allow` named the tool. Now the policy decides those calls. A worker tool that
declares open world, or a result that a tool labels `outside`, still marks the conversation.

You need no step if your workers run your own code. To keep the old behaviour:

1. In `config.yaml`, set `http: {trusted_workers: false}`.
2. Run `wardrik restart`.

### To 0.1.19: a webhook's `when`

A webhook trigger's `when` is now one expression on `event`, the request's JSON body, such as
`when: "event.action == 'opened'"`. Wardrik refuses a `when` written as policy conditions, such as
`when: "action = opened"`, in an agent file or in `config.yaml`, and the problem shows the
expression to write instead. Triggers that agents saved for themselves are rewritten when they are
read, so they need no step. To upgrade:

1. Find each `when` in your agent files and in `config.yaml`.
2. Write it as an expression. For example, `action = completed, workflow_run.conclusion = failure`
   becomes `event.action == 'completed' && event.workflow_run.conclusion == 'failure'`. A value
   that was `*` becomes `!= null`. See the [Expressions](/reference/expressions/) reference.
3. Run `wardrik doctor`, then `wardrik reload`.

### To 0.1.16: the assistant's built-in instructions

The assistant's instructions are now built in, and each release keeps them up to date.
`wardrik init` writes `base: assistant` and leaves the body for your own instructions. A file
without `base` keeps the instructions it holds. To follow the release from now on:

1. In `agents/assistant.md`, add `base: assistant` to the frontmatter.
2. Remove the body, unless you changed it. If you added to it, keep only your additions.
3. Run `wardrik reload`.

### To 0.1.15: built-in roles, policies and tools

The roles `workers` and `maintainer`, the policies `careful`, `balanced` and `hands-off`, and the
tools entry `assistant` are now built in, and each release keeps them up to date. A role or policy
that you declare with the same name replaces the built-in one. To follow the release from now on:

1. Remove `workers` and `maintainer` from `roles` in `config.yaml`, unless you changed them.
2. Remove `policies/careful.yaml`, `policies/balanced.yaml` or `policies/hands-off.yaml`, unless you
   changed it.
3. In `agents/assistant.md`, replace the list in `tools` with `[assistant]`, unless you chose the
   tools yourself.
4. Run `wardrik restart`.

### To 0.1.14: the assistant runs the deployment

`wardrik init` now gives the assistant a `maintainer` role in place of `observer`, and more verbs
in `workers`. A deployment set up before keeps its roles, so its assistant can't save settings,
reload `config.yaml`, or stop and forget agents. To let it, copy the roles from
[Assistant configuration](/build/assistant/#assistant-configuration) into `config.yaml`.

### To 0.1.8: the `knowledge` option, and what people own

MCP servers no longer take the `knowledge` option. Do this while the old release is still running,
because the new one keeps crashing if a server has the option:

1. Remove `knowledge: true` from each server in `config.yaml`.
2. Remove each server that was saved with `--knowledge`, with `wardrik server rm`.
3. After you upgrade, save those servers again without the option.
4. List each server in the `tools` of the agents that use it, such as `wiki/*`.

A role in an org no longer covers what the org's people own, such as their agents and secrets. If
several people use an agent that one of them owns, create it again with the org as its owner. See
[Built-in rules](/run/orgs/#built-in-rules).

### To 0.1.0-rc.40: saving servers, notify targets and OAuth apps

Servers, notify targets and OAuth apps are saved with a `put`, which adds the item or replaces
the one with the same name. Three names changed with it:

- In `config.yaml`, a role that allows `add` on `mcp_server`, `notify_target` or `provider`
  needs `put` instead:

  ```yaml title="~/.config/wardrik/config.yaml"
  roles:
    workers:
      rules:
        - {verbs: [read, put], kinds: [mcp_server, notify_target, provider, policy]}
  ```

  `policy` is new in this release: with it, the assistant can save the policies it writes for
  its workers. `wardrik doctor` names the tools an existing assistant file leaves out.

- An agent file or a policy that names the tools `server_add`, `notify_target_add` or
  `oauth_app_add` needs `server_save`, `notify_target_save` and `oauth_app_save`.
- The commands `wardrik server add`, `wardrik notify add` and `wardrik provider add` are now
  `wardrik server save`, `wardrik notify save` and `wardrik provider save`.

### To 0.1.0-rc.31: roles that change triggers

The `define` verb doesn't allow setting or removing triggers. Add `trigger_set` and
`trigger_remove` to each role that grants `define` and must change triggers:

```yaml title="~/.config/wardrik/config.yaml"
roles:
  workers:
    rules:
      - {verbs: [create, define, trigger_set, trigger_remove, read, ask], kinds: [agent]}
```

See [Delegation](/build/delegation/#access) for the other verbs that change part of a definition.

### To 0.1.0-rc.30: a cluster

A node on 0.1.0-rc.30 or later can't run in a cluster with a node on an earlier release. Stop
every node, then start them all on the new release. A single daemon needs no extra step.

### From 0.1.0-rc.13 or earlier: empty the store

Releases from 0.1.0-rc.14 on can't read what 0.1.0-rc.13 or an earlier release stored. Stop the
daemon and empty the store before starting the new release:

```sh
wardrik stop
mv ~/.local/share/wardrik/store ~/.local/share/wardrik/store-rc13
```

- In Docker, remove `/data/store` from the `wardrik` volume:
  `docker run --rm -v wardrik:/data alpine rm -rf /data/store`.
- With Postgres, run `TRUNCATE wardrik_store;`. With S3, delete the objects under `prefix`.
- Agents in `agents/` start again from their files, with empty conversations. Add again what
  the store kept: secrets, including the model key `wardrik init` sealed, OAuth apps, servers,
  notify targets, connections, tokens, and agents created through the API. Agents' files and
  events start empty.

Rolling back is safe until the new release saves something. The older release reports a value
that the newer release saved as unreadable, rather than reading it wrong.

After an upgrade, run `wardrik doctor`. It fails for each agent whose saved state the new release
can't read, and says why.

## Back up

| What | Where |
| --- | --- |
| Your files | `~/.config/wardrik`: `config.yaml`, `agents/`, `policies/`, `env` |
| The vault key | `~/.local/share/wardrik/vault_key`, or wherever `WARDRIK_VAULT_KEY` is stored |
| The store | `~/.local/share/wardrik/store`, the Postgres database, or the S3 bucket |

Back up the vault key separately from the store. Together they decrypt every secret.

Copy the store to a file while the daemon runs:

```sh
wardrik dump wardrik-$(date +%F).dump
```

The dump is the store as it was at one moment, and it works the same for a store on disk, in
Postgres and in S3. The command checks that the file is whole before it gives the file its name.

To restore, use a machine with an empty store and the same vault key:

```sh
wardrik stop
wardrik restore wardrik-2026-12-26.dump
wardrik start
```

In Docker Compose, stop only the daemon, and restore from standard input:

```sh
docker compose exec -T wardrik wardrik dump > wardrik.dump

docker compose stop wardrik
docker compose run --rm -T wardrik restore - < wardrik.dump
docker compose up -d
```

- Without a file name, `dump` writes to standard output, so you can compress or upload it:
  `wardrik dump | gzip > wardrik.dump.gz`.
- `restore` refuses a store that holds anything, a file that isn't whole, and a dump from a later
  release than the one that runs.
- A dump holds conversations and files in plain text. Secrets in it stay encrypted.
- For Postgres, `pg_dump` works too. For S3, so does your provider's versioning or replication.
- To move to another kind of store, see [Move to another store](/run/storage/#move-to-another-store).

## Details

- The script verifies the release against its `SHA256SUMS`. It keeps the previous release and
  removes older ones.
- The daemon regenerates the cookie and the `wardrik` command's token on startup.
- If a release can't read an agent's saved state, the agent doesn't start. This happens when a
  later release saved the state, or when the agent waits on a kind of approval that its policies
  don't have any more. The agent's status is `unreadable`, `problem` gives the reason, and messages
  to the agent return an error.
- To start an unreadable agent over with an empty conversation, define it again. For an agent in
  `agents/`, run `wardrik reload`. The agent's definition, files and events are kept.
- `~/.config/wardrik` can be kept in a dotfiles repository. Exclude `env`, which contains keys.
