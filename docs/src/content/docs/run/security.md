---
title: Security and data handling
description: "What the daemon stores and where, what leaves your deployment, how long data is kept, how to delete it, and how the daemon's ports, secrets and agents are protected."
sidebar:
  order: 5
---

Wardrik runs on your own machine or cluster, and it keeps its data in the store that you configure.
The daemon doesn't report usage, send analytics, or tell Wardrik's maintainers anything about your
deployment. Data leaves your deployment only for the services that you connect.
[What leaves the deployment](#what-leaves-the-deployment) lists them.

Wardrik runs under one operating-system user. Processes that run as that user can read its state
and use its credentials. Run the daemon on a trusted host, with a dedicated service account.

## What the daemon stores

The daemon keeps everything in one [store](/run/storage/): a directory on disk, a Postgres table,
or an S3 bucket.

| Data | What it holds | Kept until |
| --- | --- | --- |
| Agents | each agent's definition, its triggers, and the conversation that its model sees | you remove the agent |
| Conversation records | each conversation's title, which is the start of its first message, its first sender, and the times of its first and latest messages | you remove the agent |
| Events | each message, model call, tool call, approval and reply, with its content | the [retention](#retention) period ends |
| Audit log | who changed what, and who approved or denied each call that waited for a person | the [retention](#retention) period ends |
| Files | each agent's files, and each owner's shared knowledge | you delete them |
| Secrets and accounts | API keys, OAuth tokens and passwords in the [vault](/build/vault/) | you delete them |
| Tokens and the password | API tokens and the admin's password, which the store keeps only as hashes | you revoke or change them |

The daemon also writes logs to `~/.local/state/wardrik`. Logs record what the daemon does and why
something failed. An error that a model provider or a tool returns can quote part of the request,
so keep the logs as private as the store.

## What leaves the deployment

The daemon sends data only to the services that you configure:

| Service | What the daemon sends |
| --- | --- |
| Model providers | the agent's instructions, its tool descriptions, and the conversation, including tool results and the parts of files that the agent read |
| MCP servers, APIs and tool workers | the arguments of each call that an agent makes to them |
| Chat channels, such as Slack or Discord | the messages and replies in the conversations on that channel |
| Notify targets | the notices that agents send to them |
| [Computers](/build/computers/) | the commands that agents run and the files that they write there |
| A credential broker | requests for an account's credentials, with the ID of the person the agent acts for |
| An [OpenTelemetry](/run/opentelemetry/) backend | spans and log records, which carry IDs, model names, token counts and timings, but no messages, prompts, responses or tool arguments |

Each provider handles what it receives under its own terms, and those terms say how long the
provider keeps your data. If a conversation must not reach a provider, give that agent a model from
a provider that you trust with the conversation, or a model that you run yourself.

Two features download public files, and neither request sends anything about your deployment:

- The `help` tools and the `docs.search` operation read the documentation from
  `https://docs.wardrik.tech/pages.json`.
- `wardrik pack` downloads packs from the public `wardrik-dev/packs` repository on GitHub.

## Encryption

- The vault encrypts secrets and accounts with AES-256-GCM. The key is in
  `~/.local/share/wardrik/vault_key`, or in `WARDRIK_VAULT_KEY`. Back up the key separately from the
  store, because the store alone can't decrypt the secrets.
- The store keeps API tokens as SHA-256 hashes, and the admin's password as a salted PBKDF2-SHA256
  hash.
- The daemon doesn't encrypt the rest of the store, which includes conversations, events and files.
  Use an encrypted disk, or the encryption at rest of your Postgres host or your S3 bucket.
- MCP servers, webhooks and OAuth apps that people add while the daemon runs must use public HTTPS
  URLs. For local development, `allow_private_urls: true` permits private addresses.
- The HTTP API is plain HTTP. Over a network, put a proxy in front of the API that terminates TLS.

## Retention

The daemon deletes events and audit entries once they are older than `retention`, which is 30 days
by default. The daemon checks every hour. Set `retention` in `config.yaml`, or on the dashboard's
Settings page:

```yaml title="~/.config/wardrik/config.yaml"
retention: 90    # days, or infinity
```

Retention doesn't delete an agent's own conversation, its files, or its conversation records. An
agent compacts its own conversation as the conversation grows, so that its model sees a summary of
older messages instead of the messages. To delete these, follow [Delete data](#delete-data).

## Delete data

| To delete | Run |
| --- | --- |
| an agent's conversation | `wardrik agent clear AGENT`, with `--conversation ID` for a conversation other than the main one |
| one of an agent's files | `wardrik agent files rm AGENT PATH` |
| a shared knowledge file | `wardrik knowledge rm PATH` |
| an agent | `wardrik agent rm AGENT` |
| a secret | `wardrik vault rm NAME` |
| an API token | `wardrik token revoke ID` |
| everything about one person | `wardrik person erase PERSON`; see [Delete one person's data](#delete-one-persons-data) |

`wardrik agent rm` removes the agent's definition, its triggers, its files, its conversations, their
records and their events. The audit keeps the entry that says who removed the agent until the
retention period ends. You can't remove an agent that a file in `agents/` defines. Delete the file,
then run `wardrik reload`.

You can't delete events one by one. The daemon deletes an agent's events when you remove the agent,
and deletes every other event when the retention period ends. To delete events sooner, set a
shorter `retention`.

`wardrik dump` writes everything in the store to one file, including conversations and files.
Secrets stay encrypted in a dump, because the vault key isn't in it. Keep dumps as private as the
store, and delete them when you no longer need them.

### Delete one person's data

`wardrik person erase PERSON` deletes everything the store holds about one person, such as
`acme/@ana`. The HTTP API's `DELETE /v1/owners/{owner}/data` does the same.
`wardrik person export PERSON` writes what the store holds about the person first, if they asked
for a copy. See [Personal data](/reference/http-api/#personal-data) for what each line of an export
holds. The person can erase their own data, and so can an app token acting for them. Only an
`admin` binding covers another person's data.

Erasing a person does these things:

1. It revokes the person's API tokens.
2. It removes the person's agents, with their conversations, files, records and events.
3. It removes the person's private conversations on other agents, with their records and events.
4. It deletes the person's secrets and connections from the vault.
5. It removes the settings that the person saved, such as MCP servers, notify targets and policies.
6. It deletes the person's suggestions, shared knowledge, chat installations and workflow runs.
7. It writes `wardrik.person.erased` to the audit, with how many of each it removed.

When `person erase` returns, the store holds nothing of the person except these:

- The audit keeps the entries where the person acted until the [retention](#retention) period
  ends. Audit entries name who did what, never what anyone wrote. If you must delete a person's
  data within a month, keep `retention` at 30 days or less.
- An agent that a file in `agents/` declares stays, because the file defines the agent again. The
  answer lists the agent under `kept`. Delete the file, run `wardrik reload`, and erase again.
- A shared conversation that the person started stays, because other people read it. The answer
  lists each one under `kept`. Clear it with `wardrik agent clear AGENT --conversation ID`.
- Other people's records keep the person's ID where the person took part: a shared conversation's
  first sender, and the author of a shared knowledge file that an org owns.

Give the daemon an opaque ID for each person, such as `cust_42` in `Wardrik-User`, not an email
address or a name. Then the ID that stays in the audit and in other people's records doesn't say
who the person is.

To erase a person:

1. Stop acting for the person: stop sending their ID in `Wardrik-User`, and remove their bindings
   from `config.yaml`. Otherwise new data arrives while you erase.
2. Run `wardrik person erase PERSON`.
3. Run it again. The second run must remove nothing. If it removes something, data arrived after
   the first run, so go back to step 1.

The store isn't the only place that holds data. These are the operator's to delete:

- Dumps that `wardrik dump` wrote, and backups of the store.
- Postgres's write-ahead log, point-in-time recovery archives and replicas, until they expire.
- Earlier versions of objects in a versioned S3 bucket.
- The daemon's logs in `~/.local/state/wardrik`, and the records sent to an OpenTelemetry backend.
- What the deployment already sent to another service: event sinks that an embedding app adds,
  webhooks, notify targets, chat channels, model providers, MCP servers, APIs, tool workers and a credential broker.
  Each service keeps that data under its own terms.

## Ports

| | Port | Interface | Access |
| --- | --- | --- | --- |
| The HTTP API | 4747 | loopback, or `http.ip` | requests with a [token](/run/orgs/#tokens), [dashboard](/run/dashboard/) sessions, and the [public paths](/run/public-address/#exposed-paths); `/health` and `/ready` answer anyone |
| Erlang distribution | random | all | anyone with the cookie |
| epmd | 4369 | all | anyone; returns the node name and port |

Block 4369 and the distribution port at the firewall.

## Distribution

`wardrik stop` and `wardrik pid` connect to the node with the cookie in
`~/.local/share/wardrik/cookie`. Anyone with the cookie and network access to the port can run
arbitrary code on the node. `RELEASE_COOKIE` overrides the cookie, and `WARDRIK_COOKIE_FILE` sets
the file path.

## Secrets

- `${NAME}` in `config.yaml` resolves from the environment, the env file, or the vault, so the
  file contains no secrets.
- `~/.config/wardrik/env` contains keys. `wardrik doctor` fails if other users can read it.
- `~/.local/share/wardrik/cli_token` is the admin token, with full access.
- The admin's [password](/reference/config/#password) gives full access too. Use a long random
  password, because the daemon doesn't limit attempts.
- An MCP server that runs as a command runs as the daemon's user, with the daemon's environment.
  Run only servers that you trust.

## Agent permissions

A policy checks each call. After a turn reads untrusted content, its gated tools need approval.
See [Policy](/concepts/policy/) and [Untrusted content](/concepts/outside-content/).

Agents run commands in a [computer](/build/computers/), not on the host. All computers use the
deployment's Sprites token or its Kubernetes cluster, so everyone who can save a computer can spend
that Sprites account's money or the cluster's capacity. Agents never see the token or the
kubeconfig, and computers on Kubernetes get no service account token.

If you set [`media`](/reference/config/#media), agents can publish images and videos from their
computers. Anyone who has a file's link can open it.

## Files

| Directory | Contents | Readable by |
| --- | --- | --- |
| `~/.config/wardrik` | `config.yaml`, `agents/`, `policies/`, `env` | as you set it; `env` is mode `600` |
| `~/.local/share/wardrik` | the store, the cookie, `vault_key`, `cli_token` | the daemon's user |
| `~/.local/state/wardrik` | logs | the daemon's user |

`WARDRIK_CONFIG_DIR`, `WARDRIK_DATA_HOME` and `WARDRIK_STATE_DIR` override them.

## Report a vulnerability

Open the repository's
[Security tab](https://github.com/wardrik-dev/wardrik/security/advisories/new) and choose **Report a
vulnerability**. Only the maintainers see the report.
[SECURITY.md](https://github.com/wardrik-dev/wardrik/blob/main/SECURITY.md) says what to include.
