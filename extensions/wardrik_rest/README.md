# WardrikRest

**Turn an HTTP API into tools for your [Wardrik](https://hexdocs.pm/wardrik) agents.**

You give WardrikRest the API's description, such as an OpenAPI document, and choose the operations
that agents may call. Each operation becomes one tool, with the API's own sign-in and keys. Use it
for an API that has no MCP server, or whose MCP server falls short.

## Install

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_rest, "~> 0.1.0"}
  ]
end
```

## Give an agent an API

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

Load the API's description, and offer the API by name:

```elixir
{:ok, analytics} =
  WardrikRest.API.load(
    {WardrikRest.Discovery,
     url: "https://analyticsdata.googleapis.com/$discovery/rest?version=v1beta"},
    name: "ga4",
    base_url: "https://analyticsdata.googleapis.com/",
    auth: %{"oauth2" => {:credential, "google"}},
    only: ["properties_runReport", "properties_getMetadata"],
    read_only: ["properties_runReport"]
  )

children = [{MyApp.AgentRuntime, capabilities: [ga4: {WardrikRest, apis: [analytics]}]}]
```

List `ga4` in the agent's definition:

```elixir
scope = MyApp.AgentRuntime.as("maria")

Wardrik.Agent.define(scope, "agt_marketing",
  model: "anthropic:claude-haiku-4-5",
  tools: ["ga4"]
)
```

The agent gets `ga4__properties_runReport` and `ga4__properties_getMetadata`.

- Load an API once, when your app starts or adds it.
- `only` limits what the agent can call. You don't need `only` to keep model calls small, because an
  agent opens an API's tools when it needs them.
- `GET`s and the operations in `read_only` are read-only. A person must approve every other
  operation, unless the policy allows it.

## Credentials

`auth` maps each scheme the description names to a source:

- `{:credential, name}` - a person's token from the runtime's credentials. Until the person signs in,
  the call waits. [Store credentials and connect accounts](https://hexdocs.pm/wardrik/credentials.html)
  shows how to set up sign-in. A refused token is refreshed once.
- `{:key, name}` - a key from `Wardrik.Keys`, such as one an org pasted.

`headers` adds headers the description doesn't name, such as a developer token. `schemes` adds
schemes it doesn't name, such as `%{"token" => :bearer}` for an API that documents its sign-in
elsewhere. Secrets go only to `base_url`, and never into arguments, answers or errors.

## Formats

A source is a reader and what it reads, such as `{WardrikRest.Discovery, url: url}`.

- OpenAPI 3.0 and 3.1, in JSON or YAML: `WardrikRest.OpenAPI`, from a `url`, a `path` or a decoded
  `document`. WardrikRest sends JSON and form-encoded bodies. It doesn't support file
  uploads or HTTP basic authentication yet.
- Google Discovery documents: `WardrikRest.Discovery`, from a `url` or a decoded `document`.
- Other formats: a module with the `WardrikRest.Reader` behaviour, whose `read/1` returns a
  `WardrikRest.Spec`. Its schemas refer to the spec's `types` by name, and tools are fitted from
  them.

## Guides

| To | Read |
| --- | --- |
| See every option of an API | `WardrikRest.API` |
| Read OpenAPI or Google Discovery documents | `WardrikRest.OpenAPI`, `WardrikRest.Discovery` |
| Call the API as the user who asked | [Credentials](https://hexdocs.pm/wardrik/credentials.html) |
| Decide which calls need approval | [Policies](https://hexdocs.pm/wardrik/policies.html) |
| Read another kind of description | `WardrikRest.Reader` |

## Related

- [Connect MCP servers](https://hexdocs.pm/wardrik/servers.html) gives agents the tools of an MCP server.
- [Give agents HTTP APIs](https://docs.wardrik.tech/build/apis/) explains how to add an API to the daemon.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
