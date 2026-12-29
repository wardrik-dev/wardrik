# WardrikBrave

**Web search for [Wardrik](https://hexdocs.pm/wardrik) agents, through Brave's LLM Context API.**

A search returns the relevant passages of each page, not only links.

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
If you don't have a runtime yet, [Start in IEx](https://hexdocs.pm/wardrik/readme.html#start-in-iex)
shows how to define `MyApp.AgentRuntime`.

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

## Related

- [WardrikResearch](https://hexdocs.pm/wardrik_research) researches a topic in several subagents, with this search.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
