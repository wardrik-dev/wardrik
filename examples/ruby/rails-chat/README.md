# Rails chat

This example is a Rails 8 app where each person who signs in chats with their own agent. The
reply streams into the page as the model writes it, and a tool call that waits for a person shows
Approve and Deny buttons.

The app uses Turbo, Stimulus, importmap, Solid Queue, Solid Cable and SQLite. It needs no Node.

## Run it

The app connects with an app token, which acts for the people of one org. Declare the org in the
deployment's `config.yaml`:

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
inside it. Open http://localhost:3000, sign in with any name, and ask a question. Ask the agent to
save a note to see an approval.

- `WARDRIK_URL` can also be set as `wardrik_url` in `bin/rails credentials:edit`.
- `WARDRIK_MODEL` names the agent's model, `anthropic:claude-haiku-4-5` by default. The deployment
  needs the provider's key.

In your own app, run `bundle add wardrik`.

## How it works

| File | What it does |
| --- | --- |
| `config/initializers/wardrik.rb` | Reads the deployment's URL once, at boot. |
| `app/models/user.rb` | Gives each person a client that acts for them with `client.as`, and creates their agent once. |
| `app/controllers/messages_controller.rb` | Saves the question and an empty answer, then enqueues `ReplyJob`. |
| `app/jobs/reply_job.rb` | Calls `agent.stream` and hands the stream to the answer. |
| `app/models/message.rb` | Reads `stream.text`, broadcasts the text at most every 100 milliseconds, then saves `stream.reply`. |
| `app/controllers/interrupts_controller.rb` | Calls `agent.approve` or `agent.deny`, then enqueues `FollowJob`. |
| `app/jobs/follow_job.rb` | Calls `agent.follow` to stream the rest of the run from the saved cursor. |
| `app/controllers/live_replies_controller.rb` | Streams a reply as server-sent events, with no job. |

The stream ends when the run waits for a person, so a job never blocks on a decision. The answer
saves the run and the stream's cursor, and `FollowJob` picks the run up from there once every
waiting call has an answer.

## Choose a job or server-sent events

The Chat page uses a job and Turbo Streams. The Live page uses `ActionController::Live` and
server-sent events.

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

The tests stub the deployment with WebMock. They cover the job, the approval flow and the
server-sent events.

## Related

- [Connect your app](https://docs.wardrik.tech/getting-started/connect-your-app/)
- [The Ruby SDK](https://github.com/wardrik-dev/wardrik/tree/main/sdk/ruby#readme)
- [Organizations and tokens](https://docs.wardrik.tech/run/orgs/)
