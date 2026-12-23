---
title: Install a pack
description: "Install a pack of ready-made agents, with their policies and files, from the packs repository or a folder."
---

A pack is a folder of text files that describes one or more agents, their policies, their files,
the [workflows](/build/workflows/) that run them, and what they need. Wardrik's curated packs are in
[wardrik-dev/packs](https://github.com/wardrik-dev/packs). Installing a pack copies it, so a later
version of the pack doesn't change the agents you installed.

Install a pack by its name:

```sh
wardrik pack install release-watch
```

The command downloads the repository's main branch and installs the pack in the `release-watch`
folder. Before it changes anything, it shows:

- each agent, with its tools, its triggers and its policy;
- each workflow, with its jobs and what starts its runs;
- what each policy lets the agent do without asking, what it asks you about first, and what it refuses;
- the secrets, accounts, MCP servers and `config.yaml` settings that the pack needs.

After you confirm, the command does these steps:

1. It asks the pack's questions. `--set NAME=VALUE` or `--answers FILE` answers them without a prompt.
2. It asks for each secret that the vault doesn't hold, and it doesn't show what you type. A secret
   that is set in the environment, under the same name, is sealed in the vault without a prompt.
3. It asks which MCP servers each account uses, from the servers you added with
   `wardrik server save`. The pack's settings for the account, such as the tools that wait for
   approval, are added to each server's own settings.
4. It adds the pack's `local` settings, such as roles and shared workspaces, to `config.yaml`, and
   restarts the daemon.
5. It saves the pack's secrets, servers, policies, agents and workflows, and sends the pack's first
   message. Then it shows the agent's reply, as `wardrik ask` does.

A workflow that doesn't read, once every question is answered, stops the install before anything
is saved. A workflow that the pack installs belongs to the same owner as its agents, and a run that
its schedule or webhook starts acts as you.

## Install from a folder

A path with a `/` names a folder in the same format. Use it to try a pack that you are writing:

```sh
wardrik pack install ./my-pack
```

The format is described in
[FORMAT.md](https://github.com/wardrik-dev/packs/blob/main/FORMAT.md).

## Choose the names

Each agent and workflow of a pack has a name, and installing it again under the same name fails.
Use `--as` to name the agent of a one-agent pack, or `--prefix` to put a prefix before the name of
every agent. The pack's policies, notify targets and workflows are renamed to match, and so is
each workflow step's `agent`:

```sh
wardrik pack install release-watch --as deps-watch
wardrik pack install growth-team --prefix acme-
```

## Install without prompts

`--yes` installs without asking for confirmation. Give every answer with `--set`, and set each
secret in the environment:

```sh
NOTES_KEY=... wardrik pack install ./notes --yes \
  --set work="a coffee shop" --set accounts.mail=mail_work
```

## What it can't add

A harness runs a program on this machine, so `pack install` doesn't add one. If a pack needs a
harness that `config.yaml` doesn't have, add it yourself, as `wardrik init` does for Claude Code,
and then install the pack again.

An account needs an MCP server that you added first. If you have none, the command tells you to add
one:

```sh
wardrik server save mail_work --url https://mail.example.com/mcp --oauth
```

The [HTTP API](/reference/http-api/#packs) has the same steps as `packs.preview` and
`packs.install`.
