# Changelog

## Unreleased

## 0.1.5 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.4 (2026-12-28)

- The catalog's Chart instructions and Table `rows` description read more plainly.
- The catalog describes `weight` without comparing it to CSS: a component with a larger weight takes
  a larger share of the space.

## 0.1.3 (2026-12-23)

- The catalog's title is "Built-in catalog".

## 0.1.2 (2026-12-21)

- Wardrik's catalog adds `Table`, which lists records in columns, and `KeyValue`, which lists
  labeled values. `WardrikA2UI.Table` and `WardrikA2UI.KeyValue` read them, and
  `WardrikA2UI.Surface.text/1` describes them.
- A message without `"version"` is refused with that reason. Before, the refusal named its kind as
  an unexpected property.

## 0.1.1 (2026-12-20)

- A catalog's `:reference` lists each component's properties and each function's arguments, one
  per line, for a model that composes surfaces.
- Wardrik's catalog adds `Chart` to the basic catalog, for one or more series of values over time.
  `WardrikA2UI.Series` reads a chart's points, and a surface's text summarizes each series.

## 0.1.0 (2026-12-20)

- A2UI 1.0: checks messages and components against the spec, applies messages to surfaces,
  resolves bindings and the basic catalog's functions, and builds `action` messages.
