# Wardrik

**Run agents inside your Elixir app, in its own supervision tree.**

- **Rules outside the prompt.** Wardrik checks every tool call against your policy before the call runs.
- **Approvals.** A risky call waits until a person approves it.
- **Recovery.** An agent carries on after a crash or a restart, and doesn't repeat finished work.
- **Budgets and records.** At its spending limit, an agent asks a person before it spends more, or ends
  its turn. Every call is logged.

This is the library that the Wardrik server is built on. If your app isn't written in Elixir, or you
want agents to run apart from your app, [install the server](https://docs.wardrik.tech/getting-started/install/)
and connect to it over HTTP.

## Install

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"}
  ]
end
```

## Start in IEx

Set `ANTHROPIC_API_KEY` before starting `iex`.

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

defmodule MyApp.AllowAll do
  @behaviour Wardrik.Authorizer
  @impl true
  def authorize(_request, _opts), do: :ok
end

defmodule MyApp.Agents do
  @behaviour Wardrik.Resolver
  @impl true
  def resolve(_request, _opts) do
    {:ok, %Wardrik.Resolved{principal: Wardrik.principal("maria")}}
  end
end

defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app
end

{:ok, _runtime} =
  MyApp.AgentRuntime.start_link(
    authorizer: {MyApp.AllowAll, []},
    resolver: {MyApp.Agents, []}
  )

scope = MyApp.AgentRuntime.as("maria")

{:ok, agent} =
  Wardrik.Agent.define(scope, "agt_assistant",
    model: "anthropic:claude-haiku-4-5",
    instructions: "Summarize the user's notes.",
    policy: [budget: [usd: 1.00, per: :day]]
  )

Wardrik.Agent.reply(scope, agent, "Summarize this note: The release is scheduled for Friday.")
```

- The example authorizer permits every operation. Implement access checks for your app.
- The example stores data in memory. See [Run Wardrik](pages/running-wardrik.md) for persistent storage and application configuration.
- See `Wardrik.start_link/1` for runtime options.

## Guides

- [Run Wardrik](pages/running-wardrik.md)
- [Send messages](pages/talking.md)
- [Define agents](pages/definitions.md)
- [Configure triggers](pages/triggers.md)
- [Apply policies](pages/policies.md)
- [Authorize operations](pages/access.md)
- [Call operations](pages/operations.md)
- [Approve tool calls](pages/approvals.md)
- [Connect MCP servers](pages/servers.md)
- [Store credentials and connect accounts](pages/credentials.md)
- [Read events and audit records](pages/events.md)
- [Store agents and events](pages/storage.md)
- [Give agents files](pages/files.md)
- [Serve HTTP requests](pages/http.md)
- [Connect chat apps](pages/chat.md)
- [Test agents and adapters](pages/testing.md)

## Livebook examples

Start with [Wardrik in ten minutes](notebooks/tour-demo.livemd).

- [Tool policies](notebooks/policies-demo.livemd)
- [Tool call approvals](notebooks/approvals-demo.livemd)
- [Agent tools](notebooks/tools-demo.livemd)
- [Spending limits](notebooks/budgets-demo.livemd)
- [Crash recovery](notebooks/durability-demo.livemd)
- [Scheduled runs and webhooks](notebooks/triggers-demo.livemd)
- [Event logs](notebooks/events-demo.livemd)
- [Operation authorization](notebooks/access-demo.livemd)

## Related

Tools and capabilities for agents:

- [WardrikBrave](https://hexdocs.pm/wardrik_brave) searches the web.
- [WardrikResearch](https://hexdocs.pm/wardrik_research) researches a topic in several subagents.
- [WardrikRest](https://hexdocs.pm/wardrik_rest) makes tools from an HTTP API's description.
- [WardrikLua](https://hexdocs.pm/wardrik_lua) runs Lua scripts in a sandbox.
- [WardrikComputer](https://hexdocs.pm/wardrik_computer) gives agents Linux computers.
- [WardrikACP](https://hexdocs.pm/wardrik_acp) runs coding agents, such as Claude Code.

Chat apps, pages and model calls:

- [WardrikSlack](https://hexdocs.pm/wardrik_slack),
  [WardrikDiscord](https://hexdocs.pm/wardrik_discord) and
  [WardrikTelegram](https://hexdocs.pm/wardrik_telegram) connect agents to chat apps.
- [WardrikWeb](https://hexdocs.pm/wardrik_web) is a dashboard for your Phoenix app.
- [WardrikGateway](https://hexdocs.pm/wardrik_gateway) limits model calls, and fails over between models.

What Wardrik is built on:

- [WardrikCore](https://hexdocs.pm/wardrik_core) is the agent runtime.
- [WardrikProtocol](https://hexdocs.pm/wardrik_protocol) is the wire format and the typed operations.

## License

Apache-2.0
