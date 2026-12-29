# WardrikBrave

**Let your [Wardrik](https://hexdocs.pm/wardrik) agents search the web.**

An agent gets the tool `web_search`. A search returns the passages of each page that answer the
query, and not only links, so the model can use them at once. The searches use Brave's LLM Context
API, so you need an API key from Brave.

## Install

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_brave, "~> 0.1.0"}
  ]
end
```

## Give an agent web search

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

Set `BRAVE_API_KEY` and `ANTHROPIC_API_KEY`, then start `WardrikBrave` before your runtime:

```elixir
children = [
  {WardrikBrave, name: MyApp.Brave, api_key: System.fetch_env!("BRAVE_API_KEY")},
  {MyApp.AgentRuntime, capabilities: [web_search: {WardrikBrave, brave: MyApp.Brave}]}
]
```

List `web_search` in the agent's definition, and ask the agent something:

```elixir
scope = MyApp.AgentRuntime.as("maria")

{:ok, agent} =
  Wardrik.Agent.define(scope, "agt_triage",
    model: "anthropic:claude-haiku-4-5",
    tools: ["web_search"]
  )

Wardrik.Agent.reply(scope, agent, "What changed in the latest Elixir release?")
```

## Swap the provider

`WardrikBrave` implements the `Wardrik.Search` behaviour from
[WardrikCore](https://hexdocs.pm/wardrik_core/Wardrik.Search.html). To search with another provider,
write a module with the same behaviour and offer it through `Wardrik.Search` under the name
`web_search`. Agents and policies that name `web_search` don't change.

## Keys

- Each search uses `BRAVE_API_KEY` from the agent's `Wardrik.Keys` first, then `:api_key`.
- If the agent's key source always returns the key, you don't need the process. Offer `{WardrikBrave, []}` instead.
- Keys are never saved with the agent's state.
- If there's no key, the search returns an error that says the key is missing. The tool's description
  says the same. Set `:key_help` to add your own instructions for setting the key.

## Guides

| To | Read |
| --- | --- |
| Understand how agents get tools | [Give the agent a tool](https://hexdocs.pm/wardrik/first-tool.html), [Define agents](https://hexdocs.pm/wardrik/definitions.html) |
| Use another search provider, or search your own data | [`Wardrik.Search`](https://hexdocs.pm/wardrik_core/Wardrik.Search.html) |
| Give each customer their own key | [Credentials](https://hexdocs.pm/wardrik/credentials.html) |

## Related

- [WardrikResearch](https://hexdocs.pm/wardrik_research) researches a topic in several subagents, with this search.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
