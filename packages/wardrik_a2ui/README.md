# WardrikA2UI

[A2UI](https://a2ui.org) 1.0 for Elixir. In A2UI, an agent describes a UI as JSON messages, and a
renderer draws it with components that the renderer already has. This package does the part that
every renderer needs, whatever draws the components:

- It checks each message against A2UI's schema, and each component against its catalog.
- It applies messages in order, so that surfaces build up while an agent streams them.
- It resolves data bindings and function calls, and runs a component's checks.
- It builds the `action` message that a click sends back to the agent.
- It gives a surface's text, for places that can't draw components.

[WardrikWeb](https://hexdocs.pm/wardrik_web) draws surfaces with it in Phoenix LiveView.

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

## Limits

- The basic catalog is the only catalog this package ships. Catalogs that declare `allowedParents`
  or `allowedChildren` aren't checked for them.
- `callRendererFunction` and `agentFunctionResponse` messages are refused with `NOT_SUPPORTED`.
- `regex` takes A2UI's dialect, and refuses a pattern whose match takes too many steps. It doesn't
  run the spec's static check for patterns that backtrack.
- Numbers, amounts and dates are formatted in English.

`priv/v1_0` holds A2UI's schemas and basic catalog, copied unchanged from the A2UI project under
the Apache License 2.0.

## Related

- [A2UI specification](https://a2ui.org/specification/v1.0-a2ui/)
- [WardrikWeb](https://hexdocs.pm/wardrik_web)
- [Wardrik](https://hexdocs.pm/wardrik)
