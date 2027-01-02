# Wardrik

**Run agents inside your Elixir app, in its own supervision tree.**

- **Rules outside the prompt.** Wardrik checks every tool call against your policy before the call runs.
- **Approvals.** A risky call waits until a person approves it.
- **Recovery.** An agent carries on after a crash or a restart. If a call may have
  run and isn't safe to repeat, the agent asks a person first.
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

## Your first agent

Set `ANTHROPIC_API_KEY` in your terminal, start `iex`, and paste this:

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

{:ok, _pid} =
  Wardrik.start_link(
    name: MyApp.AgentRuntime,
    # Who may do what. This one allows everything.
    authorizer: {Wardrik.Authorizer.AllowAll, []},
    # Which user each agent works for. This one assigns no user.
    resolver: {Wardrik.Resolver.Nobody, []}
  )

# The user who is asking.
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, _agent} = Wardrik.Agent.define(scope, "support", model: "anthropic:claude-haiku-4-5")

{:ok, reply} = Wardrik.Agent.reply(scope, "support", "Say hello to Maria.")
IO.puts(reply.text)
```

The authorizer and the resolver connect agents to the users you already have. The authorizer is your
app's permission check: may this user do this to this agent? The resolver assigns each agent to a user.
It's the lookup that finds a record's owner. The built-in modules let you start without either.

## Learn Wardrik

Follow these guides in order. Each one adds one idea to the same support agent:

1. [Your first agent](pages/getting-started.md) asks a question in IEx.
2. [Give the agent a tool](pages/first-tool.md) lets it look up an order.
3. [Ask before a refund](pages/first-approval.md) makes a risky call wait for a person.
4. [Add agents to your app](pages/add-to-your-app.md) runs it in your supervision tree and keeps it on disk.
5. [Connect agents to your users](pages/users-and-agents.md) gives each user an agent that only they can use.

To click through the same ideas in Livebook, open [Wardrik in ten minutes](notebooks/tour-demo.livemd).

## Guides

| To | Read |
| --- | --- |
| Build agents | [Talk to agents](pages/talking.md), [Define agents](pages/definitions.md), [Agent files](pages/files.md), [Triggers](pages/triggers.md), [Workflows](pages/workflows.md) |
| Control agents | [Policies](pages/policies.md), [Approvals](pages/approvals.md), [Who may do what](pages/access.md), [Events](pages/events.md) |
| Connect services | [MCP servers](pages/servers.md), [Credentials](pages/credentials.md), [Chat apps](pages/chat.md), [HTTP](pages/http.md), [Operations](pages/operations.md) |
| Run in production | [Run Wardrik](pages/running-wardrik.md), [Run several runtimes](pages/several-runtimes.md), [Storage](pages/storage.md), [Tuning](pages/tuning.md), [Testing](pages/testing.md) |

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
