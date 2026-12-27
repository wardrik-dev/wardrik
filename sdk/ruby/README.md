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
- `context` returns the call inside `execute`: its `id`, which is also its idempotency key, its
  `agent` and `run`, and `cost(usd)` to report what it cost.

These class methods change what the deployment does with a tool:

| Method | What it does |
| --- | --- |
| `read_only` | Says that the tool changes nothing. A call to any other tool waits for a person's approval, unless the agent's policy allows it. |
| `idempotent` | Says that a call that runs again with the same `context.id` has no further effect. |
| `title "Order status"` | Sets the name people see for the tool. |
| `timeout 10.seconds` | Sets how long the server waits for a call. 60 seconds by default. |
| `max_result_bytes 16.kilobytes` | Sets the most bytes of a result that the model reads. 65,536 by default. |
| `exclusive` | Runs the tool's calls one at a time in this process. |

`timeout` and `max_result_bytes` also take plain numbers of seconds and bytes, so the gem needs no
ActiveSupport.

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

The worker logs each call, and reconnects after a drop. On SIGTERM or SIGINT, the worker answers
no new calls, waits up to `shutdown_timeout` seconds for the calls that are running, then stops.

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
shows both ways in a Rails 8 app, with approvals and one agent for each person.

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
| `Wardrik::BadRequestError` | 400: the input isn't valid. The message says what to fix. |
| `Wardrik::AuthenticationError` | 401: the token is missing, unknown or expired. |
| `Wardrik::PermissionDeniedError` | 403: the token may not do this. |
| `Wardrik::NotFoundError` | 404: the thing doesn't exist, or the token can't reach it. |
| `Wardrik::ConflictError` | 409: the request conflicts with what is there. |
| `Wardrik::RateLimitError` | 429: too many requests, or a budget is spent. |
| `Wardrik::InternalServerError` | 500 and above. |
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
