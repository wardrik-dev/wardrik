# Your first agent

Start an agent in IEx and ask it a question. You need Elixir 1.20 or later and an
[Anthropic API key](https://console.anthropic.com/). Each question costs less than a cent.

## Ask a question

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

{:ok, _agent} =
  Wardrik.Agent.define(scope, "support",
    model: "anthropic:claude-haiku-4-5",
    instructions: "You answer questions from a shop's customers. Be brief."
  )

{:ok, reply} = Wardrik.Agent.reply(scope, "support", "My name is Maria. Do you sell desks?")
IO.puts(reply.text)
```

The agent's answer is printed. The words differ each time, because a model writes them.

## What each part does

1. `Wardrik.start_link/1` starts the processes that run agents. Your app does this once, in its
   supervision tree.
2. `Wardrik.as/3` says which user you act as. The result is a scope, and every function that works
   with agents takes one first. In a web app, this is the signed-in user.
3. `Wardrik.Agent.define/3` creates the agent, or changes it if it exists. `"support"` is the agent's
   ID, and you choose it.
4. `Wardrik.Agent.reply/3` sends a message and waits for the answer.

The authorizer and the resolver connect agents to your app's users. This guide uses the two built-in
modules, which need no users. You replace both in
[Connect agents to your users](users-and-agents.md).

## Ask again

An agent remembers its conversation. In the same IEx session:

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, reply} = Wardrik.Agent.reply(scope, "support", "What's my name?")
IO.puts(reply.text)
```

The agent answers that your name is Maria. The conversation is kept in memory here, so it's gone when
you close IEx. [Add agents to your app](add-to-your-app.md) keeps it on disk.

## Next

The agent can only talk so far. [Give the agent a tool](first-tool.md) so that it can look up an order.
