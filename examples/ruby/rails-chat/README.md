# Rails chat

This example is a Rails 8 app where each person who signs in creates their own agents, and starts
conversations with each of them. The reply streams into the page as the model writes it, and a
tool call that waits for a person shows Approve and Deny buttons. The agents also call tools that
run in the app: `PastQuestionsTool` reads the person's earlier questions from the app's database,
and `ClearQuestionsTool` deletes them once the person confirms.

The app uses Turbo, Stimulus, importmap, Solid Queue, Solid Cable and SQLite. It needs no Node.

## Run it

The app uses two tokens:

1. An app token acts for the people who sign in, by their ID in the app. The app sends each
   person's messages with it.
2. A token for the tool worker answers the agents' calls to `PastQuestionsTool`. Each person's
   agent is private to that person, so this token's subject needs the `admin` role to serve
   every person's agent.

Declare the org and the worker's binding in the deployment's `config.yaml`:

```yaml
orgs:
  shop-customers: {}
bindings:
  - {org: "*", role: admin, subjects: ["user:default/@rails-chat"]}
```

Create the tokens, then start the app with their URLs:

```sh
wardrik token create rails-chat --subject app:shop-customers
wardrik token create rails-chat-tools --subject user:default/@rails-chat
export WARDRIK_APP_URL=http://wdk_APP...@127.0.0.1:4747
export WARDRIK_URL=http://wdk_TOOLS...@127.0.0.1:4747
bin/setup
```

`bin/setup` installs the gems, prepares the databases and starts the server, with the job worker
and the tool worker inside it. Open http://localhost:3000, sign in with any name, create an agent,
start a conversation with it, and ask a question. Ask the agent to save a note to see the policy's
approval. Ask it what you asked before to see it call `PastQuestionsTool`. Ask it to forget your
questions to see `ClearQuestionsTool` ask you to confirm.

- `WARDRIK_APP_URL` can also be set as `wardrik.app_url`, and `WARDRIK_URL` as `wardrik.url`, in
  `bin/rails credentials:edit`.
- `WARDRIK_MODEL` names the agent's model, `anthropic:claude-haiku-4-5` by default. The deployment
  needs the provider's key.

In your own app, run `bundle add wardrik` and `bin/rails generate wardrik:install`.

## Run the tools

In development, Puma's `plugin :wardrik` in `config/puma.rb` starts the tool worker after Puma
boots and stops the worker when Puma stops. In production, run the worker as a process of its own,
as the `Procfile` does:

```
web: bin/rails server
jobs: bin/jobs
tools: bin/tools
```

To keep the worker inside Puma in production, set `WARDRIK_IN_PUMA=1`.

## How it works

| File | What it does |
| --- | --- |
| `config/initializers/wardrik.rb` | Sets the tool worker's settings, and reads the app token's URL once, at boot. |
| `app/models/user.rb` | Gives each person a client that acts for them with `client.as`. A person has many agents, and many conversations through them. |
| `app/models/agent.rb` | Keeps the deployment's agent ID in `wardrik_id`. `current_user.agents.start!(name:)` creates the deployment's agent, with the tools `workers/past_questions` and `workers/clear_questions`, and then saves the record. If the deployment refuses, no record is saved. |
| `app/models/conversation.rb` | Keeps the deployment's conversation ID in `wardrik_id`. `Conversation#wardrik` returns `client.agent(id, conversation:)`. |
| `app/controllers/agents_controller.rb` | Lists the person's agents, and starts one. If the deployment refuses, the page shows the error. |
| `db/seeds.rb` | Starts two agents, Notes and Research, for a person named Demo. Run `bin/rails db:seed` once the tokens are set. |
| `app/controllers/conversations_controller.rb` | Starts a conversation with one of the person's agents, found with `current_user.agents.find`. |
| `app/tools/past_questions_tool.rb` | A tool class. `context.agent` names the calling agent, so the tool finds the person who owns it. |
| `app/tools/clear_questions_tool.rb` | A tool class whose `before_execute` hook calls `confirm`, so the questions are deleted only after the person approves. |
| `app/controllers/messages_controller.rb` | Saves the question and an empty answer in the conversation, then enqueues `ReplyJob`. |
| `app/jobs/reply_job.rb` | Calls `stream` on the conversation's agent and hands the stream to the answer. |
| `app/models/message.rb` | Reads `stream.text`, broadcasts the text at most every 100 milliseconds, then saves `stream.reply`. |
| `app/controllers/interrupts_controller.rb` | Finds the message among the person's own, calls `approve` or `deny` on its conversation's agent, then enqueues `FollowJob`. |
| `app/jobs/follow_job.rb` | Calls `agent.follow` to stream the rest of the run from the saved cursor. |
| `app/controllers/live_replies_controller.rb` | Streams a reply as server-sent events, with no job. |

The stream ends when the run waits for a person, so a job never blocks on a decision. The answer
saves the run and the stream's cursor, and `FollowJob` picks the run up from there once every
waiting call has an answer.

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

The tests stub the deployment with WebMock. They cover the job, the approval flow, the server-sent
events and the tool. `bin/rubocop` checks the style.

## Related

- [Connect your app](https://docs.wardrik.tech/getting-started/connect-your-app/)
- [The Ruby SDK](https://github.com/wardrik-dev/wardrik/tree/main/sdk/ruby#readme)
- [Organizations and tokens](https://docs.wardrik.tech/run/orgs/)
