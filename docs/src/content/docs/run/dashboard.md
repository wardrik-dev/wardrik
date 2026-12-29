---
title: Use the dashboard
description: "Watch agents, approve calls, and manage servers, secrets and tokens in a browser."
sidebar:
  order: 7
---

The daemon serves a web dashboard at `/web`, on the HTTP API's port. Use it to chat with agents,
see what each agent does, approve or deny its calls, check each node's resource use, and manage
MCP servers, secrets and tokens.

```sh
wardrik web
```

`wardrik web` signs you in, opens the chat in your browser, and prints the link.
`wardrik web assistant` opens a chat with the assistant. To use the dashboard from another machine,
see [From another machine](#from-another-machine).

## Signing in

- The link works once, within two minutes. Run `wardrik web` again for a new one.
- `BROWSER` names the browser to open. Over SSH, or without a display, `wardrik web` only prints
  the link, with the `ssh -L` command that forwards the daemon's port. `--print` only prints it.
- Signing in creates a token for the same user as the command. Signing out revokes the token.
- A session lasts 30 days, set by [`web.session_days`](/reference/config/#web). When a page loads
  with less than half of the session left, the session starts again, so a dashboard in use stays
  signed in.
- Each page checks the same permissions that the HTTP API checks. A user sees and changes only what
  their [roles](/run/orgs/) allow.
- A program can get a link with [`POST /v1/tokens/web`](/reference/http-api/#create-a-sign-in-link).
  Only user tokens can sign in.

## Pages

| Page | Shows |
| --- | --- |
| Chat | chat with an agent, approve its calls as they come up, and start new chats; each chat is a conversation of its own. The sidebar lists your recent chats across agents by title, with a search box, and the agents you can chat with. Opening Chat returns you to the chat you wrote in last |
| Agents | every agent and its status, conversations and runs; send a message, edit the definition, move or delete an agent. The Files tab shows the agent's [files](#files). An agent from `agents/` can't be changed here, but you can save its definition as a new agent, which doesn't get its triggers |
| Approvals | calls waiting for a person; approve or deny each |
| Audit | who changed what, and who approved or denied each call |
| Nodes | each node's memory, processes and load, what runs on it, and the agents that use the most memory |
| Operations | a form for every operation in the [HTTP API](/reference/http-api/) |
| Policies | each policy and the agents that use it. Edit a policy as YAML, which the page checks as you type, then save it. A policy from `policies/` can't be changed here, but you can save an edited copy under a new name |
| MCP servers, Secrets, Notify targets, OAuth apps | add, edit and remove each. An entry from `config.yaml` opens read-only, but you can save a copy under a new name. A secret's value is never shown, so enter it again to change the secret. Paste an `.env` file on the Secrets page to save several at once |
| Computers | save, edit and remove the [computers](/build/computers/) that agents work in, and see which agents use each |
| APIs | save, edit and remove the [HTTP APIs](/build/apis/) that agents call, and see which agents use each |
| Channels | save, edit and remove an org's or the deployment's [chat apps](/build/slack/#save-a-slack-app-while-wardrik-runs), and see which agents list each |
| Model prices | what models cost, for models the catalog has no price for. Use another model's price, or set your own. A price from `config.yaml` can't be changed here |
| Connections | your accounts on other services; connect and disconnect them |
| Health | the checks [`wardrik doctor`](/reference/cli/) runs, with failures first, and a field for each secret the deployment needs and doesn't have |
| Ceilings | spending ceilings, and what each has spent |
| Tokens | create and revoke API tokens |
| Settings | how many agents a node runs, timeouts, how long events are kept, the agents' default model and where their notifications go, the model gateway, model endpoints, where computers run and keep the files that agents share, the services that agents use, and where events are posted. See [Change settings](#change-settings) |
| Configuration | `config.yaml` as the daemon read it, with secrets hidden; edit the file to change it |

Changes made on these pages apply at once. Some changes on
the Settings page restart Wardrik first.

### Change settings

The Settings page changes a running deployment without editing `config.yaml`.

- Every node of the cluster applies a change to the model gateway or the model endpoints while it
  runs. Running agents use the change from their next turn.
- Any other change restarts Wardrik on every node, because Wardrik reads those settings as it starts.
  It takes a few seconds. Agents then go on with their work.
- A setting in `config.yaml` wins. The page shows it, and you change it in the file.
- Saved settings are kept in the [store](/reference/config/#storage), so they're part of its backups.
- If an edit to `config.yaml` makes the saved settings invalid, Wardrik starts without them. The page
  says why.
- **Reload files** does what [`wardrik reload`](/reference/cli/) does.

Scripts can read and save the same settings with the
[HTTP API](/reference/http-api/#settings) or [`wardrik config`](/reference/cli/#daemon).

### Files

The Files tab on an agent's page lists the files in the agent's workspace. Markdown files open as
formatted pages, and a link from one file to another opens that file. You can search, edit, add,
upload and delete files.

- If the agent changes a file while you edit it, the page doesn't save your version over it. It
  tells you, and keeps what you typed.
- An upload or a new file never replaces a file that has the same path.
- You can upload text files of up to 4 MiB each.

## From another machine

With [`base_url`](/reference/config/#keys) set, `wardrik web` links to
`{base_url}/web/sign-in`. Forward `/web/*` in the proxy as well as the
[public paths](/run/public-address/#exposed-paths):

```text title="/etc/caddy/Caddyfile"
agents.example.com {
	@daemon path /oauth/* /v1/hooks/* /v1/channels/* /v1/openapi.json /web/*
	handle @daemon {
		reverse_proxy 127.0.0.1:4747
	}
	handle {
		respond 404
	}
}
```

- The pages update over a WebSocket at `/web/live`. Caddy forwards it without more config.
- Each page needs a signed-in session. A request without one goes to the sign-in page.

## Turn it off

```yaml title="~/.config/wardrik/config.yaml"
web:
  enabled: false
```

`/web` then returns `404`, and `wardrik web` says the dashboard is off.
