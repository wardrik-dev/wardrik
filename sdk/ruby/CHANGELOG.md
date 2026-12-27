# Changelog

## Unreleased

- Tool classes: subclass `Wardrik::Tool`, describe the tool with `description` and `parameter`,
  and define `execute`. `read_only`, `idempotent`, `title`, `timeout` and `max_result_bytes` set
  what the deployment reads about a tool, and `context` returns the call inside `execute`. Rails
  apps get `Wardrik.configure`, `rails generate wardrik:install`, `bin/tools`, which stops cleanly
  on SIGTERM and SIGINT, and Puma's `plugin :wardrik`. `client.with_tools` and `client.stop`
  run tool classes without Rails, and `client.listen` returns an Enumerator without a block.
  A block's `context:` is a `Wardrik::ToolCall`, which `Wardrik::ToolContext` still names, and
  its `idempotency_key` is also its `id`.

## 0.1.0 (2026-12-27)

- The first release of the Ruby SDK: a method for every operation of the HTTP API, replies and
  streamed runs with a text-only stream that ends when the run waits, `follow` to resume a run,
  tools that run in your app with `tool` and `work`, approvals, app tokens that act for a person
  with `as`, lists that page, event streams that reconnect, and a check for signed webhook
  requests.
