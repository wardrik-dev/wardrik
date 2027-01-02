---
title: Files and memory
description: "Give an agent memory: what stays private to a person, what a team shares, and how to load, search and share files."
sidebar:
  order: 7
---

Add `files` to an agent, and it remembers what it learns from one conversation to the next:

```yaml title="~/.config/wardrik/agents/assistant.md"
---
description: The team's assistant.
tools: [files]
context: [MEMORY.md]
---
Before you answer someone new to this conversation, run search_memory for their name and what
they ask about. Save what the whole team should know to MEMORY.md. Never save what a person tells
you in private there, unless they ask you to.
```

## What an agent remembers

What a person says in private stays private to that person. What the agent saves to a file is for
everyone who talks to the agent.

| Memory | Who writes it | Which conversations find it |
| --- | --- | --- |
| [Digest](#digests) of a private conversation | the agent, before it sleeps | the same person's private conversations |
| [Digest](#digests) of a shared conversation, such as a Slack channel's thread | the agent, before it sleeps | all of the agent's conversations |
| [Files](#files), such as `MEMORY.md` | the agent, when its instructions or a person ask it to | all of the agent's conversations |
| [Shared knowledge](/concepts/knowledge/) | people | all conversations of every agent in the org |

[Private conversations](/concepts/agents/#private-conversations) says which conversations are private.

### An assistant for each person

Give each person an agent of their own when people tell the agent about their own work. Then the
files are private too, because no one else talks to that agent. In a chat app, set
`direct: {agent: assistant, per: member}`, and each member's direct messages go to their own agent.
See [An agent per member](/build/slack/#an-agent-per-member).

### Team memory

Share one agent when a team wants the agent to remember what the team tells it:

- Talk to the agent in a channel. The agent finds the digests of the channel's threads in every
  conversation.
- Tell the agent in its instructions what to save to `MEMORY.md`, such as the team's decisions. A
  person can also ask the agent to save something from a private conversation.
- Put what people already wrote down in [shared knowledge](/concepts/knowledge/).

The agent doesn't bring up one person's private conversation with someone else, unless it saved
something from that conversation to a file. If two groups must not see each other's files, such as a
private channel and a public one, give each group its own agent.

## Files

| Tool | Does |
| --- | --- |
| `read_file` | reads a file, with its version |
| `write_file` | writes a file, or appends with `append` |
| `edit_file` | replaces text that appears once, or everywhere with `all` |
| `list_files` | lists the files a glob matches, newest first |
| `search_files` | finds the lines a regular expression matches |
| `search_memory` | finds the files that best answer a question in plain words, best first |
| `delete_file` | deletes a file |

- Paths are relative, such as `notes/2026-10-01.md`. Directories are created as needed.
- Overwriting a file requires the version from `read_file`. A stale version is rejected.
- Files are text, up to 4 MiB.
- An agent's conversations share its files. What the agent writes in one conversation, it can read
  in another, even when the first one is private.

## Context

```yaml
context:
  files: [MEMORY.md, shared/runbooks/deploy.md]
  max_bytes: 65536
```

- Files are loaded at the start of each turn. Limits are in [`context`](/reference/agent-files/#context).
- The agent sees the files with the newest message, and sees them again only when a file changed.
- A file over the limit is truncated, and the agent is asked to shorten it.
- The agent also receives the names of the other top-level files in its workspace.

## Digests

Before an agent sleeps, it writes a digest of each conversation: a summary of under 300 words. In a
later conversation, the agent finds the digest with `search_memory`, and opens it with `read_file`.

```md title="digests/shared/C0123ABC.md"
---
conversation: C0123ABC
updated: 2026-11-11T16:04:12Z
through: msg_Xq3fA81kP2
---

Maria asked for the open incidents. Two were open; INC-41 was closed after the deploy...
```

A digest is as private as its conversation. The agent's file tools show two folders:

| Folder | Holds the digests of | Shown in |
| --- | --- | --- |
| `digests/shared/` | the agent's shared conversations | all of the agent's conversations |
| `digests/private/` | one person's private conversations with the agent | that person's private conversations |

- The file is `<conversation>.md`, or `@main.md` for the agent's main conversation. Each digest
  replaces the last.
- The agent can't change a digest. Digests aren't among the agent's own files, so `wardrik agent files`
  and the HTTP API don't show them, and an agent that mounts the workspace doesn't see them.
- `wardrik agent clear` deletes the conversation's digest.
- `wardrik person export` includes the digests of the person's private conversations, and
  `wardrik person erase` deletes them.
- Each digest covers the messages up to `through`. The model writes the next digest from the
  previous one and the messages after it. If no new message has arrived, no digest is written.
- The agent's model writes each digest. Each digest is a model call and counts toward the agent's
  budget.
- A digest of a conversation that read [untrusted content](/concepts/outside-content/) is labeled
  `outside`.
- Digests need the `files` tool. Set [`digest: false`](/reference/agent-files/#digest) to turn them
  off. With `idle_timeout: infinity`, the agent never sleeps, so it never writes a digest.

## Search memory

`search_memory` ranks the agent's files, and the digests that the conversation may read, by how well
they answer a question. It quotes each one's best passage:

```json
{"query": "pumpkin squash autumn loaf launch", "glob": "digests/**", "limit": 5}
```

```json
{"ok": true, "hits": [{"path": "digests/shared/C0123ABC.md", "line": 7, "at": "2026-11-11T16:04:12Z",
  "excerpt": "Posted the pumpkin loaf launch to X at 9:00...", "score": 3.41}]}
```

- A file matches when it contains any word of the query. Files that contain more of the words, or
  rarer ones, rank first ([BM25](https://en.wikipedia.org/wiki/Okapi_BM25)). A newer file ranks a
  little higher.
- Words match whole, in singular or plural. Other forms of a word, and synonyms, don't match, so
  the query should name the words a file might use.
- `search_memory` searches the agent's workspace, the workspaces shared with it, and the
  [digests](#digests) that the conversation may read. The results carry the labels of the files they quote.
- `search_files` finds exact text, with a regular expression.

People and apps search an agent's own files, without its digests, with
[`GET /v1/agents/{agent}/memory`](/reference/http-api/#search-memory) or
`wardrik agent files search`.

## Sharing workspaces

To give every agent the same files, use [shared knowledge](/concepts/knowledge/).

An agent mounts another agent's workspace under `shared/<mount>/`:

```yaml
# in agents/oncall.md
tools: [files]
workspace:
  shared:
    runbooks: agent:runbooks                   # read and write, if allowed
    notes: {agent: agent:notes, mode: read}
```

`config.yaml` defines who can mount each workspace. The file writes each workspace, and each
agent that may mount it, in the form `agent:NAME`. Each agent is in the same org:

```yaml title="~/.config/wardrik/config.yaml"
workspace:
  shared:
    agent:runbooks: {read: [agent:oncall, agent:triage], write: [agent:ops]}
```

Wardrik rejects mounts that are not allowed by `config.yaml`.

## Writing files from outside

People and apps write an agent's files with the CLI or the [HTTP API](/reference/http-api/#files):

```sh
wardrik agent files put triage MEMORY.md ./memory.md
wardrik agent files sync runbooks ./runbooks --delete
```

- `sync` writes each file in the directory whose content differs from the agent's copy. A
  directory kept in git can then be the source of an agent's files.
- Files written this way have no labels. The agent trusts them as it trusts its own definition.
- Agents can't use these operations. They reach other agents' files through mounts.

See [`agent files`](/reference/cli/#files) and [Skills](/build/skills/).

## Content from outside

A file written by a turn that read [untrusted content](/concepts/outside-content/) is labeled
`outside`. Reading that file applies the same label to the turn.
