# WardrikResearch

**Let your [Wardrik](https://hexdocs.pm/wardrik) agents research a question in depth.**

An agent gets the tool `deep_research`. It looks at a question from several angles at the same time,
with a researcher for each angle, and combines what they find into one report. Use it for questions
that one search can't answer, such as "How do our competitors price this?"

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
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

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

## Guides

| To | Read |
| --- | --- |
| Give the researchers a search tool | [WardrikBrave](https://hexdocs.pm/wardrik_brave) |
| Understand how agents get tools | [Give the agent a tool](https://hexdocs.pm/wardrik/first-tool.html), [Define agents](https://hexdocs.pm/wardrik/definitions.html) |
| Limit what a question may cost | [Policies](https://hexdocs.pm/wardrik/policies.html) |

## Related

- [WardrikBrave](https://hexdocs.pm/wardrik_brave) searches the web.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
