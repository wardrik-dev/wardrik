# WardrikA2UI

**Read and check user interfaces that agents describe as data.**

An agent sends messages that say "a card with a title and two buttons", and your app draws them with
the components that it already has. The messages follow [A2UI](https://a2ui.org) 1.0.

In a Phoenix app, [WardrikWeb](https://hexdocs.pm/wardrik_web) draws them for you, and
[WardrikSlack](https://hexdocs.pm/wardrik_slack) lays them out as Slack messages. Use this package
to draw them somewhere else. It does the work that comes before drawing:

- It checks each message against A2UI's schema, and each component against its catalog.
- It applies messages in order, so that surfaces build up while an agent streams them.
- It resolves data bindings and function calls, and runs a component's checks.
- It builds the `action` message that a click sends back to the agent.
- It gives a surface's text, for places that can't draw components.

## Install

```elixir
def deps do
  [
    {:wardrik_a2ui, "~> 0.1.0"}
  ]
end
```

## Apply messages

Start with the catalogs that your renderer draws, then apply each message as it arrives:

```elixir
surfaces = WardrikA2UI.Surfaces.new([WardrikA2UI.Catalog.basic()])

messages = [
  %{
    "version" => "1.0",
    "createSurface" => %{
      "surfaceId" => "greeting",
      "catalogId" => "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json",
      "dataModel" => %{"name" => "Ana"}
    }
  },
  %{
    "version" => "1.0",
    "updateComponents" => %{
      "surfaceId" => "greeting",
      "components" => [
        %{
          "id" => "root",
          "component" => "Text",
          "text" => %{"@call" => "formatString", "args" => %{"value" => "Hello, ${/name}"}}
        }
      ]
    }
  }
]

{:ok, surfaces} =
  Enum.reduce(messages, {:ok, surfaces}, fn message, {:ok, surfaces} ->
    WardrikA2UI.Surfaces.apply(surfaces, message)
  end)

{:ok, surface} = WardrikA2UI.Surfaces.fetch(surfaces, "greeting")
WardrikA2UI.Surface.text(surface)
# => "Hello, Ana"
```

A refused message changes nothing. `WardrikA2UI.Error.to_message/1` turns its error into the
`error` message that goes back to the agent, so the agent can correct it.

## Draw a surface

A renderer starts at the component with the ID `root`, and draws each component from the
surface's catalog:

- `WardrikA2UI.Surface.fetch_component/2` returns a component, or `:error` while it hasn't arrived.
  Draw a placeholder until it does.
- `WardrikA2UI.Surface.children/2` lists a component's children, each with the scope to evaluate
  it in. A template repeats its component for each item of a list in the data model.
- `WardrikA2UI.Expression.read/2` resolves a property in a scope, such as a `Text`'s `text`.
- `WardrikA2UI.Surface.put_data/3` writes what a person enters into an input, so that other
  components that read the same path show it.
- `WardrikA2UI.Action.build/3` returns the `action` message for a clicked `Button` whose action
  has an `event`.

## Charts

`WardrikA2UI.Catalog.wardrik/0` is Wardrik's catalog. It holds every component and function of the
basic catalog, with `Chart`, `Table` and `KeyValue`. `Chart` draws one or more series of values
over time as lines, filled areas or bars. Each point has a time `t` and a value `v`. The time is an
ISO 8601 date, an ISO 8601 date and time, or Unix milliseconds:

```json
{
  "id": "latency",
  "component": "Chart",
  "title": "Latency",
  "variant": "line",
  "unit": "ms",
  "series": [{ "label": "p95", "points": { "@path": "/latency/p95" } }]
}
```

`WardrikA2UI.Series.read/2` reads a chart's series in its scope, oldest point first, and leaves out
points it can't read. A chart whose points are bound to the data model grows as `updateDataModel`
messages arrive. `WardrikA2UI.Surface.text/1` summarizes each series in one line.

## Tables and labeled values

Wardrik's catalog also holds `Table` and `KeyValue`. A `Table` lists records that share fields, one
row per record. Each column names the field it shows with `key`, and a column of numbers sits at
the end with `"align": "end"`. The rows are a list of objects, or a binding to one:

```json
{
  "id": "orders",
  "component": "Table",
  "title": "Open orders",
  "columns": [
    { "key": "id", "label": "Order" },
    { "key": "total", "label": "Total", "align": "end" }
  ],
  "rows": { "@path": "/orders" }
}
```

A `KeyValue` lists a few facts about one thing under an optional title, each with a label and a
value:

```json
{
  "id": "facts",
  "component": "KeyValue",
  "title": "Order A-1043",
  "items": [{ "label": "Status", "value": { "@path": "/order/status" } }]
}
```

`WardrikA2UI.Table.read/2` and `WardrikA2UI.KeyValue.read/2` read them as text in their scope. A
row that isn't an object is left out, and a field a row doesn't have is empty.
`WardrikA2UI.Surface.text/1` writes one line for each row of a table, and
`label: value` for each labeled value. The title comes first.

## Limits

- The package ships the basic catalog and Wardrik's catalog. Catalogs that declare `allowedParents`
  or `allowedChildren` aren't checked for them.
- `callRendererFunction` and `agentFunctionResponse` messages are refused with `NOT_SUPPORTED`.
- `regex` takes A2UI's dialect, and refuses a pattern whose match takes too many steps. It doesn't
  run the spec's static check for patterns that backtrack.
- Numbers, amounts and dates are formatted in English.

`priv/v1_0` holds A2UI's schemas and basic catalog, copied unchanged from the A2UI project under
the Apache License 2.0.

## Guides

| To | Read |
| --- | --- |
| Apply the messages of a conversation | `WardrikA2UI.Surfaces`, `WardrikA2UI.Surface` |
| Read a component's values | `WardrikA2UI.Expression`, `WardrikA2UI.Scope` |
| Send a click back to the agent | `WardrikA2UI.Action` |
| Choose the components that agents may use | `WardrikA2UI.Catalog` |

## Related

- [A2UI specification](https://a2ui.org/specification/v1.0-a2ui/)
- [WardrikWeb](https://hexdocs.pm/wardrik_web)
- [Wardrik](https://hexdocs.pm/wardrik)

## License

Apache-2.0
