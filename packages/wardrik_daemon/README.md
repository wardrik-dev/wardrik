# WardrikDaemon

**The open-source server for running agents. Install it once, and connect from any app.**

`wardrik_daemon` is the server, also called the daemon. Define agents in Markdown files or over HTTP,
and send them messages from the CLI, from any HTTP client, or from the
[TypeScript](https://www.npmjs.com/package/@wardrik/sdk), [Python](https://pypi.org/project/wardrik/) and
[Ruby](https://rubygems.org/gems/wardrik) SDKs.

## Install

Runs on macOS 15 or later on Apple silicon, and on Linux x86_64 or aarch64 with glibc 2.35+.

```sh
curl -fsSL https://wardrik.tech/install.sh | sh
wardrik ask assistant "Summarize this note: The release is scheduled for Friday."
```

On macOS, you can also install the server with Homebrew. Run `brew install wardrik-dev/tap/wardrik`, then
`wardrik init`.

- At a terminal, the install goes on to `wardrik init`, which prompts for a model provider, model,
  and API key, and offers to open the chat in your browser. `WARDRIK_NO_INIT=1` skips this step, so
  that you can run `wardrik init` yourself. To name the org, run `wardrik init --org acme`.
- Select Anthropic to run the agent-file example below.
- It creates configuration files under `~/.config/wardrik` and starts the daemon.
- Existing files are preserved. On systemd, the daemon runs as a user service.
- Provider calls may incur charges. The assistant can propose worker agents and triggers; these changes require approval.
- Ask the assistant how Wardrik works, where a file is, or why an agent failed. It answers from
  the documentation, this deployment's files and the doctor's checks.

For noninteractive setup, set `MY_KEY` to your provider's API key:

```sh
wardrik init --provider anthropic --model claude-haiku-4-5 --key-from-env MY_KEY --no-service --no-ask
```

See [installation](https://docs.wardrik.tech/getting-started/install/) for containers, prerequisites, and service setup.

## Define an agent

Save this as `~/.config/wardrik/agents/triage.md`:

```markdown
---
model: anthropic:claude-haiku-4-5
---
Summarize incident reports. Include the impact and duration.
```

```sh
wardrik reload
wardrik ask triage "The API returned errors for five minutes. About 200 requests failed."
```

- The file name identifies the agent within its org.
- Agent files override `config.yaml` defaults.
- The daemon assigns an ID to each agent. HTTP requests use IDs; CLI commands accept names.
- Set `--conversation ID` to select a conversation.

See [agent files](https://docs.wardrik.tech/reference/agent-files/) for fields and tool configuration.

## Commands

```sh
wardrik ls
wardrik approval ls
wardrik doctor
wardrik help
wardrik help ask
```

Commands accept `--json`. See the [CLI reference](https://docs.wardrik.tech/reference/cli/).

## Configuration and operation

- [Configuration reference](https://docs.wardrik.tech/reference/config/)
- [Policies](https://docs.wardrik.tech/reference/policies/)
- [Storage](https://docs.wardrik.tech/run/storage/)
- [Clusters](https://docs.wardrik.tech/run/cluster/)
- [Organizations](https://docs.wardrik.tech/run/orgs/)
- [Security](https://docs.wardrik.tech/run/security/)
- [HTTP API](https://docs.wardrik.tech/reference/http-api/)
- [Troubleshooting](https://docs.wardrik.tech/run/troubleshooting/)

## Development

From this repository's checkout, with Elixir 1.20 and OTP 28:

```sh
mix deps.get
mix wardrik help
mix release
```

Use `mix wardrik` for CLI commands from source.

## Related

- [Wardrik](https://hexdocs.pm/wardrik) runs agents inside an Elixir app, without a server.
- [WardrikWeb](https://hexdocs.pm/wardrik_web) is the dashboard that the daemon serves.

## License

Apache-2.0
