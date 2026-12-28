# WardrikResearch

**Deep research for [Wardrik](https://hexdocs.pm/wardrik) agents.**

The `deep_research` tool splits a topic into angles, researches each angle in a subagent of its own at
the same time, and combines the findings into one report.

## Install

Researchers need a search tool. This example uses
[WardrikBrave](https://hexdocs.pm/wardrik_brave).

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_research, "~> 0.1.0"},
    {:wardrik_brave, "~> 0.1.0"}
  ]
end
```

## Give an agent research

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, [Start in IEx](https://hexdocs.pm/wardrik/readme.html#start-in-iex)
shows how to define `MyApp.AgentRuntime`.

Set `BRAVE_API_KEY` and `ANTHROPIC_API_KEY`, and offer both tools by name:

```elixir
children = [
  {WardrikBrave, name: MyApp.Brave, api_key: System.fetch_env!("BRAVE_API_KEY")},
  {MyApp.AgentRuntime,
   capabilities: [
     web_search: {WardrikBrave, brave: MyApp.Brave},
     deep_research: {WardrikResearch, max_concurrency: 3}
   ]}
]
```

List both tools in the agent's definition, and ask the agent for a report:

```elixir
scope = MyApp.AgentRuntime.as("maria")

{:ok, agent} =
  Wardrik.Agent.define(scope, "agt_analyst",
    model: "anthropic:claude-haiku-4-5",
    tools: ["web_search", "deep_research"]
  )

Wardrik.Agent.reply(scope, agent, "Research AI code review tools.")
```

See `WardrikResearch` for every option.

## What it returns

```elixir
%{
  "topic" => "AI code review tools",
  "report" => "...",
  "gaps" => [%{"angle" => "where this appears to be heading", "reason" => "it ran out of time"}]
}
```

- Researchers use the agent's model, middleware and tools, but can't start research of their own.
- Their spending counts toward the agent's budgets.
- A failed angle is listed in `"gaps"`. The call fails only when every angle does.
- Each researcher shows in the agent's events as `wardrik.subagent.started`, then `completed` or
  `failed`.

## Related

- [WardrikBrave](https://hexdocs.pm/wardrik_brave) searches the web.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
