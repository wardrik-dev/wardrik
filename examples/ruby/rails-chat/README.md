# Rails chat

This example is a Rails 8 app where each person who signs in starts their own agents, and starts
conversations with each of them. The reply streams into the page as the model writes it, and a
tool call that waits for a person shows Approve and Deny buttons. The agents also call tools that
run in the app: `SaveNoteTool` and `ListNotesTool` keep the person's notes in the app's database,
and `DeleteNotesTool` deletes them only after the person confirms.

The deployment keeps each conversation and its waiting calls. The app's database keeps only the
people, the deployment's ID for each agent and conversation, and the notes that the tools manage.
The conversation page reads the newest 20 messages and the waiting calls from the deployment on
every load, so a call that someone approves elsewhere, such as in the dashboard, shows as answered
on the next load. The Older messages link reads the 20 messages before those, in place of the link.

The app uses Turbo, Stimulus, importmap, Solid Queue, Solid Cable and SQLite. It needs no Node.

## Run it

The app uses one app token. The app sends each person's messages with it, acting for the person by
their ID in the app. The tool worker connects with the same token, and answers the calls of every
person's agents. The app needs no binding.

Declare the org for the app's people in the deployment's `config.yaml`:

```yaml
orgs:
  shop-customers: {}
```

Create the token, then start the app with its URL:

```sh
wardrik token create rails-chat --subject app:shop-customers
export WARDRIK_URL=http://wdk_...@127.0.0.1:4747
bin/setup
```

`bin/setup` installs the gems, prepares the databases and starts the server, with the job worker
and the tool worker inside it. Open http://localhost:3000, sign in with any name, create an agent,
start a conversation with it, and ask a question. Ask the agent to note something to see it call
`SaveNoteTool`, and ask about your notes to see it call `ListNotesTool`. Ask it to delete your
notes to see `DeleteNotesTool` ask you to confirm.

- `WARDRIK_URL` can also be set as `wardrik.url` in `bin/rails credentials:edit`.
- `WARDRIK_MODEL` names the agent's model, `anthropic:claude-haiku-4-5` by default. The deployment
  needs the provider's key.

In your own app, run `bundle add wardrik` and `bin/rails generate wardrik:install`.

## Run the tools

In development, Puma's `plugin :wardrik` in `config/puma.rb` starts the tool worker after Puma
boots and stops the worker when Puma stops. In production, run the worker as a process of its own.
This example's `Procfile` starts the worker as its own process:

```
web: bin/rails server
jobs: bin/jobs
tools: bin/tools
```

To keep the worker inside Puma in production, set `WARDRIK_IN_PUMA=1`.

## How it works

| File | What it does |
| --- | --- |
| `config/initializers/wardrik.rb` | Sets the tool worker's settings. |
| `app/models/user.rb` | Gives each person a client that acts for them with `Wardrik.client.as`. A person has many agents, many conversations through them, and many notes. |
| `app/models/agent.rb` | Keeps the deployment's agent ID in `wardrik_id`. `current_user.agents.start!(name:)` creates the deployment's agent with the three note tools, and then saves the record. If the deployment refuses, no record is saved. |
| `app/models/conversation.rb` | Keeps the deployment's conversation ID in `wardrik_id`. `Conversation#wardrik` returns `client.agent(id, conversation:)`. `Conversation#timeline` reads 20 messages with `timeline(limit:, before:)`. `reply`, `approve`, `deny` and `follow` stream the reply into the page, then refresh the page from the deployment. |
| `app/controllers/agents_controller.rb` | Lists the person's agents, and starts one. If the deployment refuses, the page shows the error. |
| `app/controllers/conversations_controller.rb` | Starts a conversation with one of the person's agents, found with `current_user.agents.find`, and shows the newest page of a conversation's `timeline` and its waiting calls from `read.interrupts`. |
| `app/controllers/messages_controller.rb` | `index` shows the page of messages before a message, in a Turbo Frame that takes the place of the Older messages link. `create` shows the question at once and enqueues `ReplyJob` with the conversation and the text. |
| `app/jobs/reply_job.rb` | Calls `Conversation#reply`, which calls `stream` on the conversation's agent and broadcasts the text at most every 100 milliseconds. |
| `app/controllers/interrupts_controller.rb` | Finds the conversation among the person's own, and approves or denies the call through the conversation's agent. When no call waits any more, it enqueues `FollowJob`. |
| `app/jobs/follow_job.rb` | Streams the rest of the run from the cursor that `InterruptsController` read before it answered. |
| `app/controllers/live_replies_controller.rb` | Streams a reply as server-sent events, with no job. |
| `app/tools/application_tool.rb` | Finds the person who owns the calling agent from `context.agent`. |
| `app/tools/save_note_tool.rb`, `list_notes_tool.rb` | Tool classes that read and write the person's notes. |
| `app/tools/delete_notes_tool.rb` | A tool class whose `before_execute` hook calls `confirm`, so the notes are deleted only after the person approves. |

The stream ends when the run waits for a person, so a job never blocks on a decision. When the
last waiting call has an answer, `FollowJob` streams the rest of the run. Nothing about the run is
saved in the app, so the page shows the same thing however the call was answered.

## Read history a page at a time

A page that reads a long conversation's whole timeline on every load spends most of the
deployment's CPU on those reads. In
[the measurements](https://docs.wardrik.tech/run/size-a-machine/#read-history-a-page-at-a-time),
a 200-message timeline took a median 292 ms to read whole and 24 ms with `limit=20`. So
`Conversation#timeline` always passes `limit:`. The Older messages link passes `before:` with the
ID of the oldest message on the page, and `more` in the answer says whether to show the link
again.

When a reply finishes, the page refreshes from the deployment and shows the newest 20 messages
again, with the Older messages link above them.

## Choose a job or server-sent events

A conversation's page uses a job and Turbo Streams. Its Live reply page uses
`ActionController::Live` and server-sent events.

1. Choose a job for chat. The reply keeps going if the person closes the tab or reloads the page,
   every open tab sees the same text, and approvals fit in the same flow. A job needs a queue and
   Action Cable, which Solid Queue and Solid Cable provide without other services.
2. Choose server-sent events for short answers that belong to one page, such as a summary or a
   suggestion. The controller writes each delta as it arrives, and no queue or Action Cable is
   involved. Each open stream holds a server thread until the run ends, so size Puma's threads for
   the streams you expect. If the connection drops, the browser reconnects with the last event ID,
   and the controller follows the same run from that cursor.

## Test it

```sh
bin/rails test
```

The tests stub the deployment with WebMock. They cover starting agents, the conversation page and
its older messages, the approval flow, the reply stream, the server-sent events and the tools.
`bin/rubocop` checks the style.

## Related

- [Connect your app](https://docs.wardrik.tech/getting-started/connect-your-app/)
- [The Ruby SDK](https://github.com/wardrik-dev/wardrik/tree/main/sdk/ruby#readme)
- [Organizations and tokens](https://docs.wardrik.tech/run/orgs/)
