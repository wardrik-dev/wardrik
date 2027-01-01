# Wardrik

[![Hex.pm](https://img.shields.io/hexpm/v/wardrik.svg)](https://hex.pm/packages/wardrik)
[![HexDocs](https://img.shields.io/badge/hex-docs-purple.svg)](https://hexdocs.pm/wardrik)
[![CI](https://github.com/wardrik-dev/wardrik/actions/workflows/ci.yml/badge.svg)](https://github.com/wardrik-dev/wardrik/actions/workflows/ci.yml)
[![Docs](https://img.shields.io/badge/docs-docs.wardrik.tech-blue.svg)](https://docs.wardrik.tech)
[![License](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![Buy Me a Coffee](https://img.shields.io/badge/buy%20me%20a%20coffee-donate-ffdd00.svg?logo=buymeacoffee)](https://buymeacoffee.com/jonlunsford)

**The open-source server for running agents. Install it once, and connect from any app.**

Your app sends an agent a message over HTTP. Wardrik calls the model, runs the tools, and keeps the
conversation, so that your app doesn't have to.

- **Rules outside the prompt.** Wardrik checks every tool call against your policy before the call runs.
- **Approvals.** A risky call waits until a person approves it, in Slack, Discord, Telegram, the terminal or your app.
- **Recovery.** An agent carries on after a crash or a restart. If a call may have
  run and isn't safe to repeat, the agent asks a person first.
- **Budgets and records.** At its spending limit, an agent asks a person before it spends more, or ends
  its turn. Every call is logged.

[Documentation](https://docs.wardrik.tech) · [Try it live](https://try.wardrik.tech) ·
[Discussions](https://github.com/wardrik-dev/wardrik/discussions)

## Install

On macOS or Linux:

```sh
curl -fsSL https://wardrik.tech/install.sh | sh
```

The script installs Wardrik, asks for a model provider and its API key, and starts the server on
port 4747. [Install](https://docs.wardrik.tech/getting-started/install/) covers Homebrew and Docker.

```sh
wardrik ask assistant "What can you do?"
```

## Connect your app

Set the admin's password, and give your app one URL:

```sh
wardrik password
export WARDRIK_URL=http://admin:PASSWORD@127.0.0.1:4747
```

In Docker Compose, `WARDRIK_PASSWORD` sets it. See the [Compose example](examples/compose).

Then create an agent and send it a message:

```ts
import { Wardrik } from "@wardrik/sdk";

const wardrik = new Wardrik(); // reads WARDRIK_URL

const { id } = await wardrik.agents.create("default", {
  name: "support",
  model: "anthropic:claude-haiku-4-5",
  instructions: "Answer customers' questions in plain words.",
});

const reply = await wardrik.agent(id).reply("How do I reset my password?");
if (reply.status === "completed") console.log(reply.text);
```

The same in Python:

```python
from wardrik import Wardrik

wardrik = Wardrik()  # reads WARDRIK_URL

support = wardrik.agents.create(
    "default",
    name="support",
    model="anthropic:claude-haiku-4-5",
    instructions="Answer customers' questions in plain words.",
)

reply = wardrik.agent(support["id"]).reply(content="How do I reset my password?")
if reply.status == "completed":
    print(reply.text)
```

The same in Ruby:

```ruby
require "wardrik"

client = Wardrik::Client.new # reads WARDRIK_URL

support = client.agents.create("default",
  name: "support",
  model: "anthropic:claude-haiku-4-5",
  instructions: "Answer customers' questions in plain words.")

reply = client.agent(support.id).reply("How do I reset my password?")
puts reply.text if reply.completed?
```

[TypeScript](sdk/typescript#readme), [Python](sdk/python#readme) and [Ruby](sdk/ruby#readme) have
SDKs. Any other language can call the [HTTP API](https://docs.wardrik.tech/build/http-api/), which
has an OpenAPI description at `/v1/openapi.json`.

## Learn more

- [Let agents call functions in your app](https://docs.wardrik.tech/build/tool-workers/)
- [Write a policy](https://docs.wardrik.tech/concepts/policy/)
- [Keep the store in Postgres or S3](https://docs.wardrik.tech/run/storage/)
- [Choose a machine](https://docs.wardrik.tech/run/size-a-machine/), with measured numbers
- [Run a cluster](https://docs.wardrik.tech/run/cluster/)

[Wardrik Cloud](https://cloud.wardrik.tech) is managed Wardrik.

## Embed it in an Elixir app

Wardrik is written in Elixir. An Elixir app can run it in its own supervision tree instead of
connecting to a server. See [`wardrik` on HexDocs](https://hexdocs.pm/wardrik).

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains the repository's layout and how to run its checks.
Report a vulnerability as [SECURITY.md](SECURITY.md) describes.

## License

[Apache 2.0](LICENSE).
