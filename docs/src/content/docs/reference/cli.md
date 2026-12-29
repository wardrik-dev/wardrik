---
title: "CLI"
description: "Wardrik CLI commands, flags, and examples."
sidebar:
  order: 1
---

Use `wardrik` to manage agents, approve calls, and operate the daemon.

```sh
wardrik agent ls
wardrik ask triage "What's new?"
wardrik approval approve triage toolu_01 --note "Only this once."
```

- `rik` is an alias: `rik ls` is `wardrik ls`.
- `wardrik help COMMAND`, or `COMMAND --help`, prints a command's usage.
- Each command calls the daemon's [HTTP API](/reference/http-api/) with the admin token in `cli_token`.
  To use another daemon, set `WARDRIK_URL` with the token in it, such as
  `https://wdk_...@agents.example.com` or `https://:wdk_...@agents.example.com`, or set
  `WARDRIK_URL` and `WARDRIK_TOKEN`. If both carry a token, the command stops and says which to
  remove.
- Use `--json` to request JSON output from commands.
- `AGENT` is a name or an agent's ID. A name is `triage` in the deployment's org, or
  `growth/triage` in another org. An ID is the `agt_...` value that `wardrik ls --json` shows.
  If an agent's name looks like another agent's ID, the command acts on the agent with that name.
- Commands on an agent take `--conversation ID` to select a conversation.
- Shortcuts: `ls`, `ask` and `follow` for `agent ls`, `agent ask` and `agent follow`.
- In an interactive terminal, commands identify pending approvals and show the approval command:
  `1 call waits on you: wardrik approval approve triage call_1`.

## Set up

| Command | Does |
| --- | --- |
| `init [--org ORG] [--provider P] [--model M] [--key-from-env VAR] [--yes] [--no-service] [--no-ask] [--set KEY=VALUE] [--answers FILE] [--instructions FILE]` | sets up the config, model, key and service, then offers what it finds on the machine, such as a coding agent; never overwrites a file. `--instructions` adds the file's text to the assistant's built-in instructions |
| `doctor` | validates the daemon's config and connections, whether or not it's running |
| `mcp` | shows the command that connects each MCP client it finds, such as Claude Code or Codex |
| `mcp serve` | serves the daemon to an MCP client over stdio; see [Manage from an MCP client](/run/mcp-clients/) |
| `version` | prints the version |
| `completion SHELL` | prints completion for `bash`, `zsh` or `fish` |

```sh
wardrik init --provider anthropic --model claude-sonnet-5 --key-from-env ANTHROPIC_API_KEY --yes
wardrik completion fish > ~/.config/fish/completions/wardrik.fish
```

## Packs

| Command | Does |
| --- | --- |
| `pack install NAME\|PATH [--as NAME] [--prefix PREFIX] [--set KEY=VALUE] [--answers FILE] [--yes]` | installs a pack of agents from [wardrik-dev/packs](https://github.com/wardrik-dev/packs), or from a folder; see [Install a pack](/build/packs/) |

`NAME` is a pack in the main branch of wardrik-dev/packs. `PATH` is a folder in the same format,
such as `./my-pack`. A `PATH` always contains a `/`. The command shows each agent's tools and
triggers, what its policy lets it do without asking, and what the pack needs, and it asks before it
changes anything. It then asks the pack's questions, each secret that the vault doesn't hold, and
which MCP servers each account uses. `--set accounts.SLOT=SERVER,SERVER` answers an account. `--as`
names the agent of a one-agent pack, and `--prefix` goes before the name of every agent.

```sh
wardrik pack install release-watch
wardrik pack install ./my-pack --prefix ops- --set accounts.mail=mail_work --yes
```

## Agents

| Command | Does |
| --- | --- |
| `agent ls [QUERY] [--all]` | lists agents and their status, with a count of each one's conversations; `--all` also lists the conversations by title and ID |
| `agent conversations [AGENT] [--search TEXT]` | lists conversations by title, the one with the latest message first, with each one's agent, status, waiting calls and ID; `AGENT` lists one agent's, and `--search` lists the ones whose title contains `TEXT` |
| `agent show AGENT` | shows an agent's definition and current activity |
| `agent ask AGENT [MESSAGE] [--no-wait]` | sends a message and streams the reply; `--no-wait` only sends; with no `MESSAGE`, opens `$VISUAL` or `$EDITOR` |
| `agent follow AGENT` | streams an agent's events until Ctrl-C; `--json` prints each event |
| `agent history AGENT` | prints the conversation |
| `agent clear AGENT` | clears the conversation |
| `agent start AGENT` | starts a stopped agent |
| `agent stop AGENT` | stops the agent until its next message |
| `agent cancel AGENT... [--all]` | stops the current turn and drops queued messages |
| `agent rm AGENT` | removes an agent and its data; doesn't remove file-defined agents |
| `agent calls AGENT` | lists running tool calls |
| `agent kill AGENT CALL` | stops one tool call |
| `agent move AGENT NODE` | restarts the agent on another node |

In an interactive terminal, `ask` and `follow` display pending calls and prompt for approval.
Press Enter to leave a call pending. The status line shows the agent’s current activity.

A `QUERY` is space-separated terms, all of which must match: text in the name or ID, `name:`,
`org:`, `user:` (as `user:acme/@jon`), `node:`, `status:idle|running|parked|asleep|unreadable`,
or `attention` (agents with calls pending approval, or with a saved state that can't be read).

```sh
wardrik ls status:parked
wardrik ask triage "What's on fire?" --conversation C1
wardrik agent follow triage --json
wardrik agent kill triage toolu_01
```

## Approvals

| Command | Does |
| --- | --- |
| `approval` | prompts for each pending call in an interactive terminal; otherwise lists pending calls |
| `approval ls` | lists calls pending approval, with the title of their conversation |
| `approval approve AGENT CALL [--note NOTE] [--phrase PHRASE]` | runs the call; the model receives the note; a call that asks you to type a phrase needs it as `--phrase` |
| `approval deny AGENT CALL [--reason REASON]` | denies the call; the model receives the reason |

```sh
wardrik approval deny triage toolu_01 --reason "Not this quarter." --conversation C1
```

## Suggestions

| Command | Does |
| --- | --- |
| `suggestion ls [--all]` | lists the open suggestions that agents made to your org; with `--all`, accepted, declined and failed ones too |
| `suggestion show NAME` | shows why a suggestion would help, and the steps that accepting it runs |
| `suggestion accept NAME` | accepts a suggestion, and runs its steps as you |
| `suggestion decline NAME [--note NOTE]` | declines a suggestion; agents read the note |

```sh
wardrik suggestion decline newsletter-digest --note "I read newsletters myself on Sundays."
```

- Use `--org` or `--user` for another owner's suggestions.
- No step runs unless you may run every step. See [Suggestions](/concepts/suggestions/).

## Policies

| Command | Does |
| --- | --- |
| `policy ls [--org ORG \| --user USER]` | lists the built-in policies, the policies in `policies/` and the policies your org saved, and which agents use each one |
| `policy check FILE` | checks the policy in FILE without saving it, and prints any problem |
| `policy save FILE` | saves the policy in FILE, without a reload |
| `policy rm NAME` | removes a saved policy |
| `policy replay AGENT FILE [--limit N]` | shows which of the agent's past tool calls the policy in FILE would decide differently |

```sh
# Write the rules to try in /tmp/careful.yaml, then:
wardrik policy replay triage /tmp/careful.yaml
```

- The file name sets the policy name. For example, `careful.yaml` holds the policy `careful`.
- `policy replay` needs a policy that the agent's definition names.
- `policy replay` doesn't run any tools or call the judge's model. It reuses the judge's recorded
  answers. If the edit adds or rewords a judge question, the calls that need that answer are listed
  but not decided.
- `--limit` sets how many of the newest calls to replay. The default is 500.
- `policy save` saves the policy for your org. Use `--org` or `--user` to save it for another owner.
- After `policy save`, running agents that use the policy apply the new version from their next
  turn.
- You can't save a policy with the same name as a file in `policies/`. To change `careful` without
  editing its file, save your version as `careful-2` and set `policy: careful-2` in the agent's
  definition.

## Triggers

| Command | Does |
| --- | --- |
| `trigger ls AGENT` | lists triggers and their next run |
| `trigger set AGENT NAME [--every E \| --at T] [--timezone TZ] [--prompt P \| --prompt-file F] [--feed URL] [--overlap skip\|queue\|settle] [--history keep\|clear] [--max-failures N]` | sets a trigger |
| `trigger rm AGENT NAME` | removes a trigger |
| `trigger pause AGENT NAME` | stops a trigger from running, and keeps it |
| `trigger resume AGENT NAME` | starts a paused trigger again |

```sh
wardrik trigger set triage standup --every "0 9 * * 1-5" --timezone Europe/Berlin --prompt "Summarise yesterday."
wardrik trigger set triage launch --at 2026-11-17T09:00 --timezone America/Los_Angeles --prompt "Publish drafts/launch.md."
```

For a file-defined agent, the next reload resets triggers to those in the file.

## Workflows

| Command | Does |
| --- | --- |
| `workflow ls` | lists the workflows, and how each one's last run ended |
| `workflow check FILE` | checks the workflow in FILE without saving it, and prints any problem |
| `workflow save FILE` | saves the workflow in FILE, without a reload |
| `workflow rm NAME` | removes a saved workflow |
| `workflow run NAME [--input NAME=VALUE ...] [--watch]` | starts a run of the workflow |
| `workflow runs NAME [--limit N]` | lists the workflow's runs, newest first |
| `workflow view RUN` | shows the run's jobs and steps, and the end of the log of each step that failed |
| `workflow watch RUN` | prints each job and step of the run as it starts and ends, until the run ends |
| `workflow cancel RUN` | stops the run's jobs where they are |
| `workflow rerun RUN [--job JOB ...] [--watch]` | runs the failed jobs of an ended run again |
| `workflow stats NAME` | shows how the workflow's last 50 runs went, job by job and step by step |

```sh
wardrik workflow run fix-issue --input issue=42 --watch
wardrik workflow rerun wfr_01JF8X5RQ2 --job test --watch
```

- Every workflow command acts on the deployment's workflows and runs. Use `--org ORG` or
  `--user USER` to act on another owner's.
- The file name sets the workflow's name. For example, `fix-issue.yaml` holds the workflow
  `fix-issue`.
- You can't save a workflow with the same name as a file in `workflows/`.
- `--input` gives one of the workflow's inputs. Give it once for each input.
- `workflow watch`, and `workflow run` or `workflow rerun` with `--watch`, exit with status 1 when
  the run doesn't succeed. A script can use the status to stop.
- `workflow rerun` without `--job` runs the jobs that failed again. With `--job`, it runs those
  jobs again. In both cases, the jobs that need them run again too.

See [Run workflows](/build/workflows/).

## Files

| Command | Does |
| --- | --- |
| `agent files ls AGENT [GLOB]` | lists the agent's files, newest first |
| `agent files cat AGENT PATH` | prints a file |
| `agent files search AGENT WORDS... [--glob G] [--limit N]` | lists the files that best answer `WORDS`, best first, with each one's best passage |
| `agent files put AGENT PATH [FILE]` | writes a file from `FILE`, or from stdin without one or with `-` |
| `agent files rm AGENT PATH` | deletes a file |
| `agent files sync AGENT DIR [--to PREFIX] [--delete]` | writes each file in `DIR` whose content differs |

```sh
wardrik agent files sync triage ./skills --to skills --delete
```

- `sync` leaves out files and directories whose names start with `.`, and files that aren't text.
- `--delete` deletes the agent's files under `PREFIX` that `DIR` doesn't have. Without it, `sync`
  only writes.
- Files written this way have no labels. See [Files and memory](/concepts/files-and-memory/).

## Shared knowledge

These apply to the deployment's org, or to `--org ORG` or `--user USER`. See
[Shared knowledge](/concepts/knowledge/).

| Command | Does |
| --- | --- |
| `knowledge ls [GLOB]` | lists the owner's shared files |
| `knowledge cat PATH` | prints a file |
| `knowledge search WORDS... [--glob G] [--limit N]` | lists the files that best answer `WORDS`, best first |
| `knowledge put PATH [FILE]` | writes a file from `FILE`, or from stdin without one or with `-` |
| `knowledge rm PATH` | deletes a file |
| `knowledge sync DIR [--to PREFIX] [--delete]` | writes each file in `DIR` whose content differs |

## MCP servers, notify targets and OAuth apps

These apply to the deployment's org, or to `--org ORG` or `--user USER`.

| Command | Does |
| --- | --- |
| `server ls` | lists MCP servers added for the owner's agents |
| `server save NAME --url URL [--secret NAME \| --oauth [--scope S] \| --broker CREDENTIAL] [--only TOOLS] [--trusted]` | adds an MCP server, or replaces the owner's server with that name; agents reference it as `NAME/*`; `--trusted` marks its results as [trusted](/build/mcp/#trust-a-servers-results) |
| `server rm NAME` | removes an MCP server |
| `notify ls` | lists notice webhooks and rooms |
| `notify save NAME --url URL [--secret NAME]` | adds a webhook, or replaces the owner's target with that name; agents use it with `notify: NAME` |
| `notify save NAME --channel CHANNEL --room ROOM` | adds a room in a channel, or replaces the owner's target with that name |
| `notify rm NAME` | removes a webhook or a room |
| `provider ls` | lists OAuth apps |
| `provider save NAME [--issuer U \| --resource U \| --authorization-endpoint U --token-endpoint U] --client-id ID [--secret NAME] [--scope S] [--flow device]` | adds an OAuth app, or replaces the owner's app with that name |
| `provider rm NAME` | removes an OAuth app |

`--secret` is the name of a vault secret, stored with the matching [`--for`](#vault).

```sh
wardrik server save crm --url https://mcp.crm.example/mcp --secret CRM_KEY --org acme
wardrik notify save ops --url https://hooks.acme.example/wardrik --secret OPS_HOOK_SECRET --org acme
wardrik provider save github --issuer https://github.com/login/oauth --client-id Iv1.abc --secret GITHUB_CLIENT_SECRET --flow device
```

## Computers

These apply to the deployment's org, or to `--org ORG` or `--user USER`. See
[Give agents computers](/build/computers/).

| Command | Does |
| --- | --- |
| `computer ls` | lists the owner's computers, and the agents that use each |
| `computer save NAME --image IMAGE [--devcontainer FILE] [--setup COMMAND] [--directory PATH] [--cpus N] [--memory-gb N] [--network DOMAIN] [--key VAR=SECRET] [--credential VAR=APP]` | saves a computer, or replaces the owner's computer with that name, then prepares it; agents use it with `tools: [NAME]`. `--devcontainer` takes the image and `postCreateCommand` from a `devcontainer.json` |
| `computer prepare NAME` | runs the computer's setup now, so agents' computers start in seconds, and shows what a failed command printed |
| `computer rm NAME` | removes a computer that no agent uses |

You can give `--setup`, `--network`, `--key` and `--credential` more than once.

## APIs

These apply to the deployment's org, or to `--org ORG` or `--user USER`. See
[Give agents HTTP APIs](/build/apis/).

| Command | Does |
| --- | --- |
| `api ls` | lists the owner's HTTP APIs, and the agents that use each |
| `api save NAME (--openapi URL \| --discovery URL) --base-url URL [--only OPERATION] [--read-only OPERATION] [--scheme NAME=bearer\|header:HEADER\|query:PARAMETER] [--key SCHEME=SECRET] [--credential SCHEME=APP]` | reads the API's description, and saves the API, or replaces the owner's API with that name; agents use it with `tools: [NAME]` |
| `api rm NAME` | removes an API that no agent uses |

You can give `--only`, `--read-only`, `--scheme`, `--key` and `--credential` more than once.

## Channels

These apply to the deployment's org, or to `--org ORG`. `--org deployment` is the deployment's own,
which serves every org. See [Save a Slack app while Wardrik runs](/build/slack/#save-a-slack-app-while-wardrik-runs).

| Command | Does |
| --- | --- |
| `channel ls` | lists the owner's chat apps, and the agents that list each |
| `channel save NAME [--type slack|discord|telegram] [--token SECRET] [--signing-secret SECRET] [--app-token SECRET] [--domain DOMAIN=ORG] [--member ID=user:ORG/@NAME] [--direct AGENT]` | saves a chat app and starts it, or replaces the owner's chat app with that name; agents use it with `channels: [NAME]` |
| `channel rm NAME` | stops and removes a chat app that no agent lists |

`SECRET` is the name of the owner's secret in the vault. You can give `--domain` and `--member` more
than once.

## Connections

Connections are your own OAuth accounts, which your agents use.

| Command | Does |
| --- | --- |
| `connection ls` | lists providers, your connections, and sign-ins in progress |
| `connection connect PROVIDER` | starts a sign-in; exits when a device sign-in is granted, declined or expired |
| `connection pair PROVIDER CODE` | completes a browser sign-in with the code from its page |
| `connection disconnect PROVIDER` | deletes the connection |

```sh
wardrik connection connect github
wardrik connection pair linear BCDF-GHJK
```

## Brokers

| Command | Does |
| --- | --- |
| `broker connect URL [--name NAME] [--yes]` | links the deployment to a credential broker that you approve in your browser; see [Link to a broker](/build/accounts/#link-to-a-broker) |

- The command seals the broker's secret as `BROKER_SECRET`, writes `broker` in `config.yaml`, and restarts the daemon.
- The broker lists the deployment by the machine's name, unless you give `--name`.
- If `config.yaml` already has a broker, the command asks before it replaces it. `--yes` replaces it without asking.

```sh
wardrik broker connect https://broker.example.com/link
```

## Vault

| Command | Does |
| --- | --- |
| `vault put NAME [--for PURPOSE]` | stores a secret from a hidden terminal prompt or stdin |
| `vault ls` | lists secret names, never values |
| `vault rm NAME` | removes a secret |
| `vault setup [--check]` | asks for each secret the deployment needs that nothing holds |
| `vault import FILE [--all] [--for PURPOSE]` | seals the secrets an env file sets |

- `put`, `ls` and `rm` apply to the deployment, or to `--org ORG` or `--user USER`. `setup` and `import` seal secrets for the deployment.
- `vault setup` finds the secrets in `config.yaml`, `agents/` and `policies/`: each `${NAME}`, each model provider's API key, `BRAVE_API_KEY` for `web_search`, and the keys of `computers` and `media`. It skips a secret that the vault or the env file already holds. `--check` lists the missing secrets and where to get each one, without asking.
- `vault import` seals each variable in the file that the deployment needs. `--all` seals every variable in the file.
- `--for` is `api_key`, `client_secret`, `header` or `signing_secret`. A secret is only used for its purpose.
- `${NAME}` in `config.yaml` resolves to the deployment's secret `NAME`.

```sh
echo "$ANTHROPIC_API_KEY" | wardrik vault put ANTHROPIC_API_KEY --for api_key --org acme
```

## Tokens

| Command | Does |
| --- | --- |
| `token create NAME --subject SUBJECT [--groups G,H] [--expires 30d]` | creates a token; prints the secret once |
| `token ls` | lists tokens, never their secrets |
| `token revoke ID` | revokes a token immediately |
| `password` | sets the admin's password, asked for or read from stdin; the last one stops working at once |

- `--subject` is a user (`user:acme/@ana`), an agent (`agent:triage` or
  `agent:growth/triage`) or an app (`app:shop-customers`). An app token acts for the people of
  its org. See [App tokens](/run/orgs/#app-tokens-act-for-your-own-users).
- `--groups` sets groups for [bindings](/reference/config/#roles-and-bindings) to match.
- `--expires` takes `s`, `m`, `h` or `d`; default `30d`.
- Managing tokens requires a binding on `token` in `"*"`. Only the admin can create a `user:admin` token.

```sh
wardrik token create ana-laptop --subject user:acme/@ana --groups payments-eng --expires 30d
wardrik token revoke mzxw6ytboi
```

## People

| Command | Does |
| --- | --- |
| `person export PERSON [-o FILE]` | writes everything the deployment holds about a person, one JSON object per line |
| `person erase PERSON` | deletes everything the deployment holds about a person, and says what it kept and why |

- `PERSON` is a person in an org, such as `acme/@ana`.
- Without `-o`, `person export` writes to standard output. With `-o`, it writes the file only once
  the export is whole.
- `person erase` asks for no confirmation. Run it again to check that nothing of the person is
  left: the second run removes nothing.
- The person can run these for themselves. Only an `admin` binding covers another person. See
  [Delete data](/run/security/#delete-data).

```sh
wardrik person export acme/@ana -o ana.ndjson
wardrik person erase acme/@ana
```

## Daemon

| Command | Does |
| --- | --- |
| `serve` | runs the daemon in the foreground, logging to the terminal |
| `start` | starts the daemon in the background |
| `stop` | stops the daemon |
| `restart` | stops the daemon and starts it again, through systemd if that runs it |
| `pid` | prints the daemon's process ID |
| `logs` | tails the daemon's logs |
| `service install` | installs the systemd user service |
| `service uninstall` | removes the systemd user service |
| `status` | prints the URL, and the agent count per node |
| `web [AGENT]` | opens the [dashboard](/run/dashboard/)'s chat in your browser, signed in, with AGENT if given; `--print` only prints the link |
| `reload [AGENT...]` | rereads agent files on every node |
| `config show` | shows the [settings](/run/dashboard/#change-settings) saved while the daemon runs, in JSON |
| `config save FILE` | replaces the saved settings with those in FILE. Wardrik applies changed `models` settings while it runs, and restarts to use any other |
| `dump [FILE]` | copies everything the store holds to FILE, or to standard output, while the daemon runs or is stopped; only the admin can |
| `restore FILE` | fills an empty store from a dump, while the daemon is stopped; `-` reads standard input |
| `audit [--limit N] [--before N]` | prints the audit log, newest first, 100 entries at a time. An entry is a change, or a call that someone approved or denied. The WHO column names the person, and any app token that acted for them, such as `shop-customers/@cust_42 via app:mzxw6ytboi`; the last line gives the command that prints the older ones |
| `failure KEY` | prints a failure that had no plain words, by the key its message gave, such as `fail_k3m9q2x7v4bnq5r`, for an hour after it happened |
| `uninstall [--purge] [--yes]` | stops the daemon and removes what install.sh installed; keeps the config, keys and store unless `--purge` |

```sh
wardrik service install
wardrik reload triage
wardrik config show > settings.json
wardrik config save settings.json
```
