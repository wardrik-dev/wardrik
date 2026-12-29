# WardrikCore

**Run agents as processes in your Elixir app.**

An agent answers questions, calls your functions as tools and waits for a person when a call needs
approval. Every model call and tool call runs through your code.

Most apps should start with [Wardrik](https://hexdocs.pm/wardrik), which is built on this package
and adds users, permissions, policies, budgets, triggers and chat apps: see [Your first
agent](https://hexdocs.pm/wardrik/getting-started.html). Use WardrikCore alone when you want only
the agents, and your app does the rest.

## Install

```elixir
def deps do
  [
    {:wardrik_core, "~> 0.1.0"}
  ]
end
```

## Start an agent

Set `ANTHROPIC_API_KEY` before starting `iex`.

```elixir
Mix.install([{:wardrik_core, "~> 0.1.0"}])

children = [
  {WardrikCore.Backends.MemoryStore, name: :agents},
  {WardrikCore, backend: {WardrikCore.Backends.MemoryStore, name: :agents}}
]

Supervisor.start_link(children, strategy: :rest_for_one)

{:ok, agent} = WardrikCore.start_agent(agent_id: "triage", model: "anthropic:claude-haiku-4-5")
:ok = WardrikCore.ask(agent, "What's on fire?")
```

`MemoryStore` loses agents when the node stops. To keep them, see
[Agent storage](pages/running-agents.md#agent-storage).

## Learn WardrikCore

Follow these guides in order:

1. [Run agents](pages/running-agents.md) starts an agent, controls it, and keeps it when your app restarts.
2. [Tools](pages/tools.md) lets an agent call your functions.
3. [Middleware](pages/middleware.md) runs your code around every call, and can make a call wait for a person.
4. [Who sent a message](pages/principals.md) lets an agent act for the person who asked.
5. [Credentials](pages/credentials.md) gives tools a person's tokens and your own API keys.
6. [Events](pages/events.md) follows an agent from a command line or a web page.
7. [Tracing](pages/tracing.md) sends what agents do to a tracing service.

The modules you write tools and middleware with are named under `Wardrik`, because every `wardrik_*`
package uses them: `Wardrik.Tool`, `Wardrik.Capability`, `Wardrik.Context`, `Wardrik.Middleware`,
`Wardrik.Credentials`, `Wardrik.Keys`, `Wardrik.Principal` and `Wardrik.Format`.

## Related

- [Wardrik](https://hexdocs.pm/wardrik) adds policies, MCP servers, secret storage, OAuth, event logs and
  HTTP.
- [WardrikProtocol](https://hexdocs.pm/wardrik_protocol) is the wire format and the typed operations.

## License

Apache-2.0
