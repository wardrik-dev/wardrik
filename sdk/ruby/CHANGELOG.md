# Changelog

## Unreleased

## 0.1.8 (2026-12-30)

- No changes to the SDK. This version is released together with wardrik_protocol 0.1.31.

## 0.1.7 (2026-12-29)

- No changes to the SDK. This version is released together with wardrik_protocol 0.1.30.

## 0.1.6 (2026-12-29)

- Saving a notify target takes a `channel` and a `room` in place of a `url`, to notify a room in a chat app.

## 0.1.5 (2026-12-29)

- No changes to the SDK. This version is released together with wardrik_protocol 0.1.28.

## 0.1.4 (2026-12-28)

- `workflows_secrets`, which says whether each secret that a workflow reads is found.

## 0.1.3 (2026-12-28)

- `Wardrik::Policy` serves an app policy: it decides how a person is asked about a call that your
  app doesn't run, such as a call to an MCP server's tool. It sets the message, makes the person
  type a phrase, or refuses the call. Map patterns to policy classes with `config.policies`, or
  call `Wardrik::Client#with_policies`. Agents never get a policy as a tool.
- `Tool#confirm` takes `phrase:`, which the person must type to approve the call.
  `Outcome#phrase` holds it, `assert_confirms` takes `phrase:`, and the RSpec matcher
  `confirm_call` takes `with_phrase`.
- `ToolCall#name` is the name of the call that an app policy decides.
- An interrupt's `reason` can be `tool_challenge`. Such an interrupt has `phrase`, the phrase that
  the person types to approve the call, and an approval passes it as `phrase`.
- A tool that declares some arguments with `parameter` still lists the other keywords of
  `execute`, and a keyword without a default stays required. Before, declaring one argument left
  the others out, so the model didn't send them and the call failed with a missing keyword.
- `Wardrik::Client#stop` lists no tools before it waits for the running calls, so the server sends
  new calls to other workers instead of to the stopping worker, and a rolling deploy of workers
  loses no call.
- A worker waits a random time before it connects again, up to a delay that starts at 0.5 seconds
  and doubles to at most 10 seconds, so that workers that lost a server node together don't all
  connect again at once. Before, every worker waited the same delay, of up to 30 seconds.
  Each attempt waits up to 3 seconds for a connection, not 10, so an attempt that reaches a node
  that has gone fails sooner.
- Breaking: `agent.timeline` reads the newest 20 items of a conversation, not the whole
  conversation. Pass `limit:` for another page size. `more` says whether older items exist, and
  `before:`, the ID of a page's first item, reads the page before it. `agent.each_timeline_page`
  yields every page, newest first, to read the whole conversation.
- `client.handler` returns a Rack app that answers calls to the same tools as `work`, one signed
  HTTP request at a time, so your app keeps no socket open. In a Rails app,
  `mount Wardrik.handler, at: "/wardrik/tools"` serves the classes in `app/tools`. It checks each
  request's Standard Webhooks signature with `secret:`, which defaults to
  `ENV["WARDRIK_WORKER_SECRET"]` and takes an array while you rotate it. The deployment lists your
  app's URL under `workers:` in `config.yaml`.
- The tool classes that the worker finds on its own leave out a class that a Rails app reloaded
  away, so the worker offers a tool's latest code.
- The reference for `calls` says that it returns an empty list while the agent is asleep, with
  wardrik_daemon 0.1.43 or later.
- A request that the server answers with `503` and a `Retry-After` header, as when an agent is busy
  starting, is sent again after that many seconds, up to 2 times. `max_retries:` in
  `Wardrik::Client.new` changes how many times, and `0` turns it off.
- A `503` raises `Wardrik::UnavailableError`, a subclass of `Wardrik::InternalServerError`, so a
  `rescue Wardrik::InternalServerError` still catches it.

## 0.1.2 (2026-12-27)

- `context.user` is the person's ID as your app names it, as `cust_42`, when the
  worker runs with an app token and the server is wardrik_daemon 0.1.42 or later. A worker that
  runs with a `user:` token gets the whole ID, as `acme/@ana`.
- `client.as(id).export_data` yields everything the deployment holds about a person, one line at a
  time, and `erase_data` deletes it. `person.export` and `person.erase` are the operations
  underneath.
  They need wardrik_daemon 0.1.42 or later.

## 0.1.1 (2026-12-27)

- A tool class takes `open_world` when every result holds content from strangers, such as web pages,
  and `label "outside"` labels a single result. `Client#tool` takes `open_world:`, and a block's
  `context.label` does the same. After such a result, the agent's gated calls need a person's
  approval, unless the policy lists them under `allow_after`. `Wardrik::Outcome#labels` has the
  call's labels.
- `Wardrik.client.work` offers the tools that `Wardrik.config.tools` returns, as the docs say. Before,
  it offered only the tools added with `with_tools` or `tool`, so a script that called it directly
  offered none.
- A tool can `deny` a call, or `confirm` it with a person first, from `execute` or from the new
  `before_execute`, `around_execute` and `after_execute` hooks, which also take `if:`, `unless:`
  and `skip_*_execute`. `arguments` returns the call's arguments, and `context` adds
  `conversation`, `user`, `metadata`, `confirmed?`, `logger` and `to_h`. `agent.reply` and
  `agent.stream` take `metadata:` for your app's own tools. `requires_approval` with a block
  confirms the calls that the block picks.
- `require "wardrik/rspec"` adds `confirm_call`, `deny_call`, `succeed_with` and `call_tool`, and
  `require "wardrik/minitest"` adds `assert_confirms`, `assert_denies` and `call_tool`.
  `rails generate wardrik:tool` writes a spec or a test.
- In a Rails app, each call runs inside the app's reloader, an uncaught error is reported to
  `Rails.error`, each call is instrumented as `execute.wardrik`, and `config.wardrik` sets the
  gem's settings. `on_error` and `executor` set the same outside Rails.
- `Tool#call` runs a tool's hooks and `rescue_from` handlers.
- The 400, 401 and 403 errors are `InvalidRequestError`, `UnauthorizedError` and `ForbiddenError`,
  the API's own error types, as in the Python SDK. `BadRequestError`, `AuthenticationError` and
  `PermissionDeniedError` still work.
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
