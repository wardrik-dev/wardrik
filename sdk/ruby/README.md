# Wardrik SDK for Ruby

The Ruby client for [Wardrik](https://github.com/wardrik-dev/wardrik), the open-source server for
running agents. Create agents, send them messages, follow their events, approve their calls, and act
for the people who use your app.

```sh
bundle add wardrik
```

The gem runs on Ruby 3.2 or later, and depends only on the standard library.

## Connect

Start a [Wardrik daemon](https://docs.wardrik.tech/getting-started/connect-your-app/) and configure
its model provider key. Create a token for your app where the daemon runs. The command prints the
token once:

```sh
wardrik token create my-app --subject user:default/@my-app
```

Put the token in the server's URL, before the `@`:

```sh
export WARDRIK_URL=http://wdk_...@127.0.0.1:4747
```

```ruby
require "wardrik"

client = Wardrik::Client.new
```

- `url:` defaults to `ENV["WARDRIK_URL"]`, then `http://127.0.0.1:4747`.
- `token:` defaults to the token in the URL, then `ENV["WARDRIK_TOKEN"]`. The client sends it as
  `Authorization: Bearer` and calls the URL without it.
- The token in a URL is its password, as in `http://admin:PASSWORD@127.0.0.1:4747`, or its name if
  the URL has no password.
- If there is no token, `Wardrik::Client.new` raises an `ArgumentError`. It also raises one if the
  URL carries a token and `token:` or `WARDRIK_TOKEN` gives another.
- `timeout:` is the number of seconds a request may take, 60 by default. `stream_timeout:` is the
  number of seconds a stream may stay quiet before it reconnects, 300 by default.
- `max_retries:` is how many times a request is sent again after the server answers `503` with a
  `Retry-After` header, as when an agent is busy starting, 2 by default. The client waits the
  seconds that the header names. A message sent again keeps its `id`, so the agent gets it once.

### Rails

Add the gem, then run the install generator:

```sh
bundle add wardrik
bin/rails generate wardrik:install
```

The generator adds `config/initializers/wardrik.rb`, `app/tools/application_tool.rb` and
`bin/tools`. In a Rails app, the gem reads its settings by convention:

- The URL comes from `WARDRIK_URL`, or else from `wardrik.url` in the app's credentials. The token
  comes from the URL, from `WARDRIK_TOKEN`, or else from `wardrik.token` in the credentials.
- The worker is named for the app, and logs to `Rails.logger`.

Change a setting in the initializer:

```ruby
# config/initializers/wardrik.rb
Wardrik.configure do |config|
  config.name = "storefront"
end
```

`Wardrik.client` returns the client that the settings describe, made once:

```ruby
reply = Wardrik.client.agent("support").reply("Where is order 1042?")
```

A client holds no connection between requests, so threads and processes can share one client.

## Send an agent a message

This program creates an agent once, sends it a question, and prints the answer. Save it as
`ask.rb` and run `ruby ask.rb`:

```ruby
require "wardrik"

client = Wardrik::Client.new
model = ENV.fetch("MODEL", "anthropic:claude-haiku-4-5")

support = client.agents.find("default", name: "support").first ||
  client.agents.create("default", name: "support", model: model,
    instructions: "Answer questions about orders, in plain words.")

reply = client.agent(support.id).reply("Where is order 1042?")
puts reply.completed? ? reply.text : reply.status
```

- `default` is the org that owns the agent. Use your own org's name if `config.yaml` sets one.
- An agent's name is unique in its org. A second `agents.create` with the same name raises a
  `Wardrik::ConflictError`, so the program looks for the agent first.
- `reply` returns a `Wardrik::Reply`. Its `status` is `"completed"`, `"waiting"`, `"failed"` or
  `"cancelled"`, and `completed?`, `waiting?`, `failed?` and `cancelled?` test it.

## Agents

`client.agent(id)` returns a `Wardrik::Agent` and makes no request. Its methods call the agent's
operations:

```ruby
agent = client.agent("support")

agent.read.status                      # => "idle"
agent.ask(content: "Check the queue.")  # queues a message and returns at once
agent.define(model: "anthropic:claude-sonnet-4-5", instructions: "Answer in French.")
client.agents.retrieve("support")      # the same as agent.read
client.agents.forget(agents: ["support"])
```

- Each operation of the [HTTP API](https://docs.wardrik.tech/reference/http-api/) is a method. The
  method takes the IDs in the operation's path by position, and the operation's other fields as
  keywords.
- An answer is a `Wardrik::Record`. Read a field as a method, as in `agent.status`, or with `[]`, as
  in `agent[:status]`. `to_h` returns a hash with symbol keys.
- `"me"` names the caller as an owner, as in `client.agents.create("me", ...)`.

## Conversations

An agent keeps one history. To talk with several people separately, give each one a conversation:

```ruby
conversation = client.agent("support", conversation: Wardrik.new_conversation_id)
conversation.reply("Hi, I'm Ana.")
conversation.reply("What's my name?").text  # => "Your name is Ana."
```

Store the conversation's ID to continue it later. Methods that can act on a conversation act on
it, and methods that act only on the agent, such as `define`, ignore it.

### Read a conversation

`timeline` reads the newest 20 items of a conversation, oldest first. Each item is a message that
someone sent or a run that answered:

```ruby
page = conversation.timeline
older = conversation.timeline(before: page.items.first.id) if page.more

conversation.each_timeline_page(limit: 100) { |each| puts each.items.size }
```

- `limit:` sets how many items a page holds.
- `more` is true when the conversation has older items. `before:`, the ID of a page's first item,
  reads the page before it.
- `each_timeline_page` yields every page, newest first. It reads the next page only when it needs
  one, and returns an Enumerator without a block.

## Stream a reply

`stream` sends a message and returns a stream of the run that answers it. `text` yields only
the text as it arrives:

```ruby
stream = client.agent("support").stream("Write a haiku about queues.")
stream.text.each { |delta| print delta }
reply = stream.reply
```

`reply` returns the finished reply: its `status`, its `text`, the calls that wait, and the `run`.
The stream ends when the run completes, fails or is cancelled, and also when the run waits for a
person, so a background job never blocks on a decision.

Iterate the stream itself to get every event of the run, or pass a block:

```ruby
client.agent("support").stream("Look up order 1042.") do |event|
  puts event.type
end
```

The [events reference](https://docs.wardrik.tech/reference/events/) lists every event type.

After a person answers a waiting call, or after a dropped connection, `follow` reads the rest of
the same run from the stream's `cursor`:

```ruby
stream = agent.follow(reply.run, after: stream.cursor)
stream.text.each { |delta| print delta }
```

## Approve a call

A tool that changes something waits for a person unless the agent's
[policy](https://docs.wardrik.tech/concepts/policy/) allows it. Then `reply` returns a waiting
reply with the calls that wait:

```ruby
agent = client.agent("support")
reply = agent.reply("Refund order 1042.")

if reply.waiting?
  reply.interrupts.each do |call|
    puts "#{call.message} #{call.arguments.to_h}"
    agent.approve(call.id)  # or agent.deny(call.id, reason: "Refunds need a manager.")
  end
end
```

`client.interrupts.list` lists the calls that wait across every agent the token can reach.

## Give agents tools in your app

A tool is a class whose `execute` runs in your app, with your app's code and data. In a Rails app,
tools live in `app/tools`:

```ruby
# app/tools/order_status.rb
class OrderStatus < ApplicationTool
  description "Returns an order's status"
  parameter :order_id, description: "The order's ID, such as ord_1234"
  read_only

  def execute(order_id:)
    order = Order.find_by(id: order_id) or raise "No order #{order_id}. Order IDs look like ord_1234."
    {id: order.id, status: order.status}
  end
end
```

`bin/rails generate wardrik:tool OrderStatus` writes a new tool class.

- The model calls the tool by its class's name, underscored: `order_status`. An agent can call it
  when its `tools` include `workers/*` or `workers/order_status`.
- `execute`'s keywords are the arguments. A required keyword is a required argument, and a
  keyword with a default is optional. `parameter` gives an argument a `type:` and a
  `description:`, and `of:` gives the type of an array's items, as in
  `parameter :ids, type: :array, of: :integer`. `parameters` takes a whole JSON Schema.
- `execute` returns a String, a Hash, an Array or nil. Raise an exception to fail the call, and
  the model reads its message. `rescue_from` turns an exception into a result instead, and `halt`
  ends the call with a result.
- `context` returns the call inside `execute` and its hooks: its `id`, which is also its
  idempotency key, its `agent`, `conversation` and `run`, `cost(usd)` to report what it cost, and
  the fields under [Context](#context). `arguments` returns the call's arguments as a frozen Hash
  with Symbol keys.

These class methods change what the deployment does with a tool:

| Method | What it does |
| --- | --- |
| `read_only` | Says that the tool changes nothing. A call to any other tool waits for a person's approval, unless the agent's policy allows it. |
| `idempotent` | Says that a call that runs again with the same `context.id` has no further effect. |
| `open_world` | Says that every result holds content from strangers, such as web pages or email. After such a result, the agent's gated calls need a person's approval, unless its policy lists them under `allow_after`. |
| `title "Order status"` | Sets the name people see for the tool. |
| `timeout 10.seconds` | Sets how long the server waits for a call. 60 seconds by default. |
| `max_result_bytes 16.kilobytes` | Sets the most bytes of a result that the model reads. 65,536 by default. |
| `exclusive` | Runs the tool's calls one at a time in this process. |

`timeout` and `max_result_bytes` also take plain numbers of seconds and bytes, so the gem needs no
ActiveSupport.

A tool's results are trusted. A tool that returns content from strangers only sometimes, such as a
customer's email, calls `label "outside"` on those results instead of declaring `open_world`:

```ruby
class ReadTicket < ApplicationTool
  description "Returns a support ticket"
  read_only

  def execute(ticket_id:)
    ticket = Ticket.find(ticket_id)
    label "outside" if ticket.from_customer?
    {id: ticket.id, body: ticket.body}
  end
end
```

### Deny or confirm a call

A tool can refuse a call with `deny`, or have a person confirm it first with `confirm`. Keep these
rules in a `before_execute` hook, apart from what the tool does:

```ruby
class RefundTool < ApplicationTool
  description "Refunds part of an order"
  before_execute :check_limits

  def execute(order_id:, amount:)
    refund = Refund.create!(order_id:, amount:, idempotency_key: context.id)
    {refund: refund.id}
  end

  private

  def check_limits
    deny "Refunds over $5,000 aren't allowed." if arguments[:amount] > 5_000
    confirm "Refund $#{arguments[:amount]} on #{arguments[:order_id]}?" if arguments[:amount] > 500
  end
end
```

- `deny(reason)` ends the call. The model reads the reason as the call's denial.
- `confirm(message)` ends the call the first time, and the call waits for a person, who sees
  `message` on the same approval card as a policy's ask. If the person approves, the deployment
  sends the call again with the same `context.id`, `context.confirmed?` is true, and `confirm`
  returns. If the person denies, the model reads their reason.
- Code before `confirm` runs on both runs, so call `confirm` before the tool changes anything: in
  a `before_execute` hook, or at the top of `execute`.
- The agent's policy decides first. A tool can ask where the policy allows the call, but it can't
  skip the policy's ask or denial.
- `deny` and `confirm` work in `execute` and in every hook, and `rescue_from` doesn't catch them.
- `requires_approval { |amount:, **| amount > 500 }` is a short way to write a hook that confirms
  when the block returns true.

### Hooks

`before_execute`, `around_execute` and `after_execute` run code around `execute`, as Active Job's
`before_perform`, `around_perform` and `after_perform` run around `perform`:

```ruby
class ApplicationTool < Wardrik::Tool
  around_execute :in_account, if: -> { context.metadata[:account_id] }
  after_execute { context.logger.info("#{name} answered #{context.id}") }

  private

  def in_account(&)
    Current.set(account: Account.find(context.metadata[:account_id]), &)
  end
end
```

- Each hook takes method names or a block, and `if:` or `unless:` with a method name or a proc.
- Hooks run in the order they're declared, and a subclass inherits its parent's.
  `skip_before_execute :name`, `skip_around_execute` and `skip_after_execute` remove one.
- An around hook runs the rest of the call when it yields. If an around hook doesn't yield, or a
  before hook calls `throw :abort`, the call is denied.
- After hooks run only when `execute` returns. They don't run for a call that was denied, that
  waits for a person, or that raised.

A module can add hooks to every tool that includes it, with `ActiveSupport::Concern`:

```ruby
module BusinessHours
  extend ActiveSupport::Concern

  included do
    before_execute :check_business_hours
  end

  private

  def check_business_hours
    deny "This can wait for business hours." unless Time.current.on_weekday?
  end
end
```

Without Active Support, use Ruby's own `self.included`:

```ruby
module BusinessHours
  def self.included(tool)
    tool.before_execute { deny "This can wait for business hours." if Time.now.saturday? || Time.now.sunday? }
  end
end
```

### Context

`context` carries what the deployment knows about the call:

| Field | What it is |
| --- | --- |
| `id` | The call's ID. It stays the same when the call runs again, so it is also its idempotency key. |
| `idempotency_key` | The same as `id`. |
| `confirmed?` | True when a person approved the call's `confirm`. |
| `agent` | The calling agent's ID. |
| `conversation` | The conversation's ID, or nil for the agent's main conversation. |
| `run` | The run's ID, which the run's events also carry. |
| `user` | The ID of the person or principal that the call acts for, such as the person your app names with `client.as`. |
| `metadata` | The metadata that your app attached to the message that started the run, as a frozen Hash with Symbol keys. Empty when it attached none. |
| `logger` | The gem's logger, `Rails.logger` in a Rails app. |
| `to_h` | The fields above as a Hash, for a log line or an error report. |

Your app attaches metadata when it sends the message. The model doesn't read it:

```ruby
agent.reply("Refund order A1.", metadata: {account_id: Current.account.id})
```

### Test a tool

`call_tool` calls a tool as the deployment would, with its hooks and `rescue_from` handlers, and
returns a `Wardrik::Outcome`. `confirmed: true` runs the call as it runs after a person confirms
it, and `context:` sets the call's `user`, `metadata` and other fields. The outcome's `labels` holds
the labels that the call put on its result with `label`.

With RSpec, `require "wardrik/rspec"` adds matchers:

```ruby
require "wardrik/rspec"

RSpec.describe RefundTool do
  it "asks before a large refund" do
    expect(RefundTool).to confirm_call(order_id: "A1", amount: 600).with_text(/Refund \$600/)
  end

  it "refuses a refund that is too large" do
    expect(RefundTool).to deny_call(order_id: "A1", amount: 6_000).with_reason(/aren't allowed/)
  end

  it "refunds once a person confirms" do
    outcome = call_tool(RefundTool, confirmed: true, context: {metadata: {account_id: 7}}, order_id: "A1", amount: 600)
    expect(outcome).to succeed_with(a_hash_including(:refund))
  end
end
```

With Minitest, `require "wardrik/minitest"` adds assertions to `Minitest::Test` and
`ActiveSupport::TestCase`:

```ruby
require "wardrik/minitest"

class RefundToolTest < ActiveSupport::TestCase
  test "asks before a large refund, and refunds once a person confirms" do
    assert_confirms RefundTool, /Refund \$600/, order_id: "A1", amount: 600
    assert_denies RefundTool, /aren't allowed/, order_id: "A1", amount: 6_000
    assert call_tool(RefundTool, confirmed: true, order_id: "A1", amount: 600).ok?
  end
end
```

`bin/rails generate wardrik:tool` writes a spec when the app has a `spec` folder, and a test
otherwise.

### In a Rails app

- Each call runs inside the app's reloader, as a job does, so it returns its database connections
  and resets `ActiveSupport::CurrentAttributes` when it ends. In development, the call sees code
  you changed.
- An exception that no `rescue_from` handler catches is reported to `Rails.error`, with
  `context.to_h` as its context. Outside Rails, set `on_error`:

  ```ruby
  Wardrik.configure { |config| config.on_error = ->(error, context) { warn "#{error.message} #{context.to_h}" } }
  ```

- Each call is instrumented as `execute.wardrik`. The payload has the `tool`, the call's
  `context`, and the `outcome`: `:ok`, `:denied`, `:confirm` or `:failed`. A call that
  raised also has `exception` and `exception_object`.

  ```ruby
  ActiveSupport::Notifications.subscribe("execute.wardrik") do |event|
    Rails.logger.info("#{event.payload[:tool].name} #{event.payload[:outcome]} in #{event.duration.round} ms")
  end
  ```

- `config.wardrik` in `config/application.rb` or an environment file sets the same settings as
  `Wardrik.configure`, such as `config.wardrik.shutdown_timeout = 30`.

### Run the tools

The worker connects to the deployment and answers calls to every tool class. Run it in one of
two ways:

1. Run `bin/tools` as a process of its own, such as a line in a `Procfile`:

   ```
   web: bin/rails server
   tools: bin/tools
   ```

2. Run it beside Puma, which starts the worker after it boots and stops it when it stops. Add the
   plugin to `config/puma.rb`:

   ```ruby
   plugin :wardrik
   ```

The worker logs each call, and reconnects after a drop. On SIGTERM or SIGINT, the worker lists no
tools, so the server sends its new calls to other workers, waits up to `shutdown_timeout` seconds
for the calls that are running, then stops.

### Answer calls over HTTP

The deployment can call your tools over signed HTTP requests instead, so your app keeps no socket
open. The deployment lists your app's URL under `workers:` in its `config.yaml`, and signs each
request with a secret that your app holds in `WARDRIK_WORKER_SECRET`. Mount the handler in
`config/routes.rb`:

```ruby
mount Wardrik.handler, at: "/wardrik/tools"
```

- The handler answers calls to the same tool classes as `bin/tools`, and reads them again for each
  request, so it offers a tool's latest code in development.
- It refuses a request that isn't signed with the secret, or was signed more than five minutes
  ago, with `401`.
- Each call runs in the thread of its request, and must answer within your server's HTTP timeout.
  Use `bin/tools` for tools that take longer.
- `context.cancelled?` stays false: if the deployment stops waiting, it closes the connection.
- `Wardrik.handler` makes its client on the first request, so the routes load without the token
  or the secret. Rails can then precompile assets without a token or secret.

### Without Rails

Pass an array of tool classes to `with_tools`, then call `work`, which answers calls until the
process stops:

```ruby
require "wardrik"

class OrderStatus < Wardrik::Tool
  description "Returns an order's status"

  def execute(order_id:) = {id: order_id, status: "shipped"}
end

Wardrik::Client.new(name: "shop").with_tools([OrderStatus]).work
```

`client.tool` offers a block instead of a class, with the same settings as keywords:

```ruby
client = Wardrik::Client.new(name: "shop")

client.tool("order_status", description: "Returns an order's status", read_only: true,
  input: {order_id: {type: "string"}}) do |order_id:, context:|
  {id: order_id, status: "shipped", agent: context.agent}
end

client.work
```

`client.stop` stops `work` from another thread, after the calls that are running finish.

Outside Rails, `client.handler` returns the Rack app. `secret:` defaults to
`ENV["WARDRIK_WORKER_SECRET"]`, and takes an array while you rotate the secret:

```ruby
# config.ru
client = Wardrik::Client.new(name: "shop").with_tools([OrderStatus])
map("/wardrik/tools") { run client.handler(secret: ENV.fetch("SHOP_WORKER_SECRET")) }
```

## Act for the people who use your app

An app token acts for the people of its org, so one token serves all of your app's users. Create
one where the daemon runs, for an org that holds only your app's users:

```sh
wardrik token create storefront --subject app:shop-customers --expires 365d
```

`client.as(user_id)` returns a client that names one person in each request, by their ID in your
app:

```ruby
client = Wardrik::Client.new(url: ENV.fetch("WARDRIK_APP_URL"))
customer = client.as("cust_42")

assistant = customer.agents.create("me", name: "assistant", model: "anthropic:claude-haiku-4-5")
customer.agent(assistant.id).reply("What can you do?")
```

- The person needs no setup. They exist as soon as a request names them.
- Each person reaches only what they own. Another person's agent raises a `Wardrik::NotFoundError`.
- [App tokens](https://docs.wardrik.tech/run/orgs/#app-tokens-act-for-your-own-users) explains how
  to set up the org.

## Export and erase a person's data

`export_data` yields everything the deployment holds about the person a client acts for, one line
at a time, and `erase_data` deletes it:

```ruby
File.open("export-cust_42.ndjson", "w") do |file|
  customer.export_data { |line| file.puts(JSON.generate(line.to_h)) }
end

erasure = customer.erase_data
erasure.removed.agents # => 1
```

- A secret's line has its name and kind, never its value.
- Without a block, `export_data` returns an Enumerator that reads the export when you iterate it.
- If the export ends before its last line, reading it raises `Wardrik::APIConnectionError`.
- `erasure.removed` counts what the erasure deleted, and `erasure.kept` lists what it kept and why.
  Calling `erase_data` again removes nothing more.

## Stream in Rails

The gem has no Rails dependency, and Rails needs no extra code from it. There are two ways to
stream a reply to a browser:

1. **A background job with Turbo Streams.** A controller saves the message and enqueues a job.
   The job reads `stream.text` and broadcasts the text with
   `Turbo::StreamsChannel.broadcast_update_to`, at most every 100 milliseconds. The reply keeps
   going if the person closes the tab, and a waiting call shows Approve and Deny buttons. Choose
   this way for chat that people come back to.
2. **`ActionController::Live` with server-sent events.** The controller writes each delta with
   Rails' own `ActionController::Live::SSE`. Every record has `to_json`, and `stream.cursor` is a
   good event ID for resuming. Each open stream holds a server thread until the run ends. Choose
   this way for short answers where a job queue is too much.

```ruby
class RepliesController < ApplicationController
  include ActionController::Live

  def show
    response.headers["Content-Type"] = "text/event-stream"
    sse = SSE.new(response.stream)
    stream = Wardrik::Client.new.agent("support").stream(params.require(:content))
    stream.text.each { |delta| sse.write({delta: delta}, event: "delta") }
    sse.write(stream.reply.to_h, event: "reply")
  ensure
    sse&.close
  end
end
```

The [Rails chat example](https://github.com/wardrik-dev/wardrik/tree/main/examples/ruby/rails-chat)
shows both ways in a Rails 8 app, where each person has several agents, each with its own
conversations, and approves their calls.

## Lists

A list that the API answers a page at a time returns a `Wardrik::Page`. Iterating it fetches the
next page only when it needs one:

```ruby
client.agents.list.each { |agent| puts agent.name }
client.conversations.list(agent: "support", limit: 20).first(5)
```

`data` is the current page's items, and `next_page` fetches the next page.

## Events

`listen` yields the events of some agents as they happen, with the cursor after each one. Save the
cursor and pass it as `after:` to resume where you stopped:

```ruby
client.listen(agents: ["support"], types: ["wardrik.run.completed"], after: saved_cursor) do |event, cursor|
  save(event, cursor)
end
```

- The stream reconnects after a drop and resumes after the last cursor.
- An event can arrive twice. Use its `id` to drop the second one.
- `agent.stream_events` follows one agent's events in the same way.

## Webhooks

The daemon can post every event to a URL, and signs each request with the deployment's
`EVENTS_SECRET`. See [Receive events at a URL](https://docs.wardrik.tech/reference/events/#receive-events-at-a-url).
`Wardrik::Webhook.read` checks the signature and returns the parsed body:

```ruby
class WardrikEventsController < ActionController::API
  def create
    events = Wardrik::Webhook.read(request.raw_post,
      signature: request.headers["x-wardrik-signature"],
      secret: Rails.application.credentials.wardrik_events_secret)
    events.each { |event| WardrikEventJob.perform_later(event) }
    head :no_content
  rescue Wardrik::SignatureError
    head :unauthorized
  end
end
```

Notices with a `secret` are signed the same way, so `Wardrik::Webhook.read` checks them too.

## Errors

Every error is a `Wardrik::Error`. A failed request raises a `Wardrik::APIError` with the HTTP
`status`, the API's error `type`, its `message`, and the `request_id` to quote when you ask for
help.

| Error | When |
| --- | --- |
| `Wardrik::InvalidRequestError` | 400: the input isn't valid. The message says what to fix. |
| `Wardrik::UnauthorizedError` | 401: the token is missing, unknown or expired. |
| `Wardrik::ForbiddenError` | 403: the token may not do this. |
| `Wardrik::NotFoundError` | 404: the thing doesn't exist, or the token can't reach it. |
| `Wardrik::ConflictError` | 409: the request conflicts with what is there. |
| `Wardrik::RateLimitError` | 429: too many requests, or a budget is spent. |
| `Wardrik::InternalServerError` | 500 and above. |
| `Wardrik::UnavailableError` | 503: a part of the server is unavailable or busy, after `max_retries` tries. A subclass of `Wardrik::InternalServerError`. |
| `Wardrik::APIConnectionError` | The server couldn't be reached. `Wardrik::APITimeoutError` is a subclass. |

## Development

Run these commands in `sdk/ruby` of a repository checkout:

```sh
bundle install
bundle exec rake generate  # after the protocol changes
bundle exec rake           # the generated code, the reference, the style check and the tests
```

`lib/wardrik/operations.rb` is generated from `../../packages/wardrik_protocol/priv/v1` and
`../../packages/wardrik_daemon/priv/openapi.json`, or from `WARDRIK_PROTOCOL` and `WARDRIK_DAEMON`.

## Related

- [Connect your app](https://docs.wardrik.tech/getting-started/connect-your-app/)
- [Tools in your app](https://docs.wardrik.tech/build/tool-workers/)
- [Ruby SDK reference](https://docs.wardrik.tech/sdk/ruby/readme/)
- [HTTP API reference](https://docs.wardrik.tech/reference/http-api/)
- [Events reference](https://docs.wardrik.tech/reference/events/)
- [`@wardrik/sdk`](https://www.npmjs.com/package/@wardrik/sdk), the TypeScript SDK
- [`wardrik` on PyPI](https://pypi.org/project/wardrik/), the Python SDK
