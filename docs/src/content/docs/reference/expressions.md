---
title: "Expressions"
description: "The expressions that a webhook trigger's when and a workflow's keys use."
sidebar:
  order: 7
---

A webhook trigger's `when` is an expression, and so are a workflow's `if` keys. You can wrap an
expression in `${{ }}` or leave the wrapper out.

```yaml
when: "event.action == 'completed' && event.workflow_run.conclusion == 'failure'"
```

## Contexts

A context is a value that an expression reads by name.

| Where | Context | Value |
|---|---|---|
| A webhook trigger's `when` | `event` | The request's JSON body. A body that isn't JSON is `null`. |
| A workflow's `if`, `outputs`, `prompt`, `send-back` and `strategy.matrix` | `inputs`, `needs`, `steps` and others | The run's values. See [Run workflows](/build/workflows/#expressions). |

A trigger refuses an expression that names any other context when you save the trigger. A
workflow refuses such an expression when you save the workflow.

## Values

- Text goes in single quotes: `'completed'`. Write `''` for a quote inside the text.
- Numbers: `42`, `-1.5`, `1e3` and `0xff`.
- `true`, `false` and `null`.

## Properties

- `event.issue.title` and `event['issue']['title']` read a property.
- `event.labels[0]` reads the first item of a list.
- `event.labels.*.name` is a list of the `name` of every label.
- A property that doesn't exist is `null`. Reading a property of `null` is also `null`, so
  `event.missing.deeper` doesn't fail.
- Property names are matched without regard to case when no property has the exact name.

## Operators

The operators are listed from the one applied first to the one applied last.

| Operator | Meaning |
|---|---|
| `( )` | Grouping |
| `[ ]`, `.` | Property |
| `!` | Not |
| `<`, `<=`, `>`, `>=` | Comparison |
| `==`, `!=` | Equality |
| `&&` | And |
| `\|\|` | Or |

- `==` compares text without regard to case. `'Completed' == 'completed'` is `true`.
- When the two sides have different types, both are compared as numbers. `null` and `false` are
  `0`, `true` is `1`, and text is read as a number. `'1' == 1` is `true`. Text that isn't a number
  isn't equal to any number.
- A list or a map is never equal to anything.
- `&&` and `||` return one of their two values: `event.label || 'none'` is `'none'` when the
  request has no label.
- `false`, `0`, `''` and `null` count as false. Every other value counts as true, including an
  empty list.

## Functions

Function names are matched without regard to case.

| Function | Returns |
|---|---|
| `contains(search, item)` | `true` if the text `search` contains `item`, without regard to case, or if the list `search` holds a value equal to `item`. |
| `startsWith(text, start)` | `true` if `text` starts with `start`, without regard to case. |
| `endsWith(text, ending)` | `true` if `text` ends with `ending`, without regard to case. |
| `format(text, value0, value1, ...)` | `text` with `{0}` replaced by `value0`, `{1}` by `value1`, and so on. Write `{{` and `}}` for braces. |
| `join(list, separator)` | The list's values joined with `separator`, which is `,` if you leave it out. |
| `toJSON(value)` | The value as JSON text. |
| `fromJSON(text)` | The value that the JSON `text` holds. |

If `fromJSON` is given text that isn't JSON, the expression counts as false.
