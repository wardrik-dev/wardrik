---
title: Troubleshooting
description: "Check daemon status, validate configuration, and resolve common setup and runtime errors."
sidebar:
  order: 9
---

Start with the daemon’s status, configuration checks, and logs:

```sh
wardrik status    # is it running?
wardrik doctor    # is the config valid?
wardrik logs      # tail the log
```

```text
ok    env            /home/me/.config/wardrik/env sets 3 variables
ok    config         /home/me/.config/wardrik/config.yaml reads
ok    storage        keeps everything on this node's disk, under /home/me/.local/share/wardrik/store
ok    vault          1 key from /home/me/.local/share/wardrik/vault_key, which seals
ok    mcp linear     lists 23 tools at mcp.linear.app:443
FAIL  mcp crm        answers at mcp.crm.example:443, but initialize gets 401: invalid key
FAIL  mcp notes      runs npx, which isn't on this machine's PATH
ok    agents         2 agent files and 1 policy read
```

- `wardrik doctor` reads the same files as the daemon, so it works when the daemon won't start.
- `wardrik doctor` asks each MCP server that has a URL for its tools, and sends the server's
  headers. For a server that uses each user's account, or headers stored in the vault, it only
  checks that the server answers.
- Under systemd, the log is `journalctl --user -u wardrik -f`. Under `wardrik serve`, it's the
  terminal.
- To send the log, with traces of each request and turn, to an observability backend, see
  [Export telemetry](/run/opentelemetry/).

## Common problems

- **The daemon does not start.** Run `wardrik doctor`. For configuration parse errors, it reports
  the file and line number.
- **A `${NAME}` is unset.** Set it in `~/.config/wardrik/env` and run `wardrik restart`. `vault put` needs a
  running daemon.
- **An agent file has an error.** Run `wardrik doctor`, fix the reported error, then run `wardrik reload`.
- **An agent is missing a server's tools.** A new server in `config.yaml` needs a restart. A server
  that's down has no tools.
- **A policy change has no effect.** The daemon reads `policies/` at startup. Run `wardrik restart`.
- **The HTTP API doesn't respond.** Another process may be using port 4747. Set `http.port`.
- **An agent stopped replying.** `wardrik approval ls` lists its pending calls.
  `wardrik agent history AGENT` shows how its turns ended.
- **A trigger didn't run.** `wardrik trigger ls AGENT` shows its next run.
- **`404` for a resource that exists.** The token's user has no binding in its org. See
  [Organizations, roles, and tokens](/run/orgs/).
- **A chat member cannot access an agent.** Map their email domain under `channels.<name>.domains`, or
  their member ID under `members`.
- **`wardrik` reports the daemon isn't started.** The command reads its token from
  `~/.local/share/wardrik/cli_token`, which the daemon writes on startup.
- **The service can't find a program `doctor` found.** systemd's `PATH` differs from your shell's.
  Use the full path.
