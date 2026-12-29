# WardrikProtocol

**The functions that you call agents with, and the description of
[Wardrik](https://hexdocs.pm/wardrik)'s HTTP API.**

If you use `wardrik`, you already have this package. It holds `Wardrik.Agent`, the module that you
ask agents questions with, and the other modules that take a `Wardrik.Scope`. New to Wardrik? Start
with [Your first agent](https://hexdocs.pm/wardrik/getting-started.html).

It also describes the HTTP API as data, for programs that talk to Wardrik in another way: operations
as one [OpenAPI](https://spec.openapis.org/oas/v3.1.0) document, and events as
[CloudEvents](https://cloudevents.io).

## Install

```elixir
def deps do
  [
    {:wardrik_protocol, "~> 0.1.0"}
  ]
end
```

## Call an operation

Each function takes a scope. Get the scope from the Wardrik runtime in your app:

```elixir
scope = MyApp.AgentRuntime.as("maria")
Wardrik.Agent.ask(scope, "agt_1", "Hi", conversation: "C1")
Wardrik.Agent.approve(scope, agent: "agt_1", interrupt: "call_1", conversation: "C1")
```

- See [Run Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) for runtime setup.
- See `Wardrik.Agent` for parameter conventions and operation reference.

## Check an event

`WardrikProtocol.schema/1` inlines every `$ref`, so any JSON Schema validator can use it. With
[JSV](https://hexdocs.pm/jsv), in a fresh IEx session:

```elixir
Mix.install([{:wardrik_protocol, "~> 0.1.0"}, {:jsv, "~> 0.26"}])

event = %{
  "specversion" => "1.0",
  "id" => "019a3c40-0000-7000-8000-000000000001",
  "source" => "wardrik://local/agents/agt_1",
  "type" => "wardrik.run.started",
  "subject" => "runs/run_1",
  "time" => "2026-11-06T12:00:00Z",
  "datacontenttype" => "application/json",
  "dataschema" => "urn:wardrik:schema:v1:run.started",
  "traceparent" => "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",
  "data" => %{"run" => %{"id" => "0af7651916cd43dd8448eb211c80319c", "message_ids" => ["msg_1"]}}
}

envelope = JSV.build!(WardrikProtocol.schema("cloudevent"))
data = JSV.build!(WardrikProtocol.schema("run.started"))

{:ok, _event} = JSV.validate(event, envelope)
{:ok, _data} = JSV.validate(event["data"], data)
```

* Schemas are in `priv/v1`, one JSON file each. `run.started.json` is the `data` of
  `wardrik.run.started`.
* `WardrikProtocol.types/0` lists every event type.
* Live events, such as `message.delta`, are never stored. Their schemas set `"x-wardrik-live": true`.

## Look up an operation

```elixir
%{path: path, conversation: route, input: input} = WardrikProtocol.operation("agent.ask")
path
# => "/v1/agents/{agent}/messages"

route
# => "/v1/agents/{agent}/conversations/{conversation}/messages"

{:ok, _input} = JSV.validate(%{"agent" => "agt_1", "content" => "Hi"}, JSV.build!(input))
```

* `openapi.json` names each operation by its `operationId`, such as `agent.ask`. HTTP, the CLI and
  agents' tools use the same IDs.
* `input` is one schema for the path, query and body together.
* `x-wardrik-action` is what the caller must be allowed to do. `x-wardrik-effect` is `read`,
  `change` or `destructive`.
* Your app chooses its agents' IDs. An ID has 1 to 255 characters, and no control characters. In a route, `{agent}` is
  one URL-encoded segment.

## Guides

| To | Read |
| --- | --- |
| Talk to agents | `Wardrik.Agent`, [Talk to agents](https://hexdocs.pm/wardrik/talking.html) |
| Approve and deny calls | `Wardrik.Interrupts`, [Approvals](https://hexdocs.pm/wardrik/approvals.html) |
| Build settings pages for your users | `Wardrik.Policies`, `Wardrik.Servers`, `Wardrik.Secrets`, `Wardrik.Workflows` |
| Follow what agents do | `Wardrik.Events`, [Events](https://hexdocs.pm/wardrik/events.html) |
| Call operations by ID | `WardrikProtocol`, [Operations](https://hexdocs.pm/wardrik/operations.html) |

## Related

- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.
- [WardrikWeb](https://hexdocs.pm/wardrik_web) is a dashboard built on these operations.

## License

Apache-2.0
