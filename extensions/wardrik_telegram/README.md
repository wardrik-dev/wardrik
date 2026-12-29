# WardrikTelegram

**Let people talk to your [Wardrik](https://hexdocs.pm/wardrik) agents in Telegram.**

A person writes to the bot in a private chat, or mentions it in a group, and the agent answers
there. When an agent needs approval for a call, such as a refund, it asks in the same conversation,
with Approve and Deny buttons.

The bot asks Telegram for its messages, so it needs no public address. One bot serves every chat
that it's in. To set it up, make a bot, and then add the channel to your runtime.

## Make the bot

1. In Telegram, open a chat with [@BotFather](https://t.me/BotFather) and send `/newbot`.
2. Choose a name, and a username that ends in `bot`.
3. Copy the token that BotFather sends. This is `token`.

In a cluster, one node asks Telegram for messages, and another takes over when that node goes down.
Give each deployment its own bot, because Telegram sends a bot's messages to one place only.

## Set up

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_telegram, "~> 0.1.0"}
  ]
end
```

In `config/runtime.exs`:

```elixir
config :my_app, MyApp.AgentRuntime,
  channels: [
    telegram:
      {WardrikTelegram,
       token: System.fetch_env!("TELEGRAM_BOT_TOKEN"),
       owner: "acme",
       identities: {MyApp.ChatMembers, []},
       agents: {MyApp.ChatAgents, []}}
  ]
```

`MyApp.ChatMembers` says who each Telegram user is in your app. The bot tells anyone it doesn't know
their Telegram user ID when they send `/start`:

```elixir
defmodule MyApp.ChatMembers do
  @behaviour Wardrik.Chat.Identities

  @impl true
  def identify(%{member: "123456789"}, _opts), do: {:ok, %Wardrik.Principal{id: "maria"}}
  def identify(_request, _opts), do: {:error, "Ask an admin to add you."}
end
```

`MyApp.ChatAgents` names the agent that answers in private chats:

```elixir
defmodule MyApp.ChatAgents do
  @behaviour Wardrik.Chat.Agents

  @impl true
  def find_agent(%{direct?: true}, _opts), do: {:ok, "acme/assistant"}
  def find_agent(_request, _opts), do: :default
end
```

List the channel in an agent's definition to offer the agent in groups:

```elixir
scope = MyApp.AgentRuntime.as("maria")

Wardrik.Agent.define(scope, "acme/assistant",
  model: "anthropic:claude-haiku-4-5",
  channels: ["telegram"]
)
```

`WardrikTelegram.check/1` checks the token, and returns the links that open a chat with the bot and
add the bot to a group. See `Wardrik.Chat` for `identities`, rooms and approvals, and
`WardrikTelegram` for every option.

## Where agents answer

- In a private chat, the agent that the channel's `:agents` names answers every message. The chat is
  one conversation.
- In a group, an agent answers each message that mentions the bot. When only one agent lists the
  channel, that agent answers at once. When several do, the bot asks which one should.
- A reply to any message of a conversation goes on with it, without a mention.
- A button has the agent answer every message in the group. Telegram shows a bot only mentions,
  commands and replies to the bot, unless the bot is an admin of the group.

## Notices

Post to a chat when an agent finishes, fails or waits on someone:

```elixir
Wardrik.Agent.define(scope, "acme/digest",
  model: "anthropic:claude-haiku-4-5",
  notify: %{to: ["telegram:123456789"], on: ["finished", "failed"]}
)
```

The chat is a person's user ID, a group's ID, or the username of a public group or channel, such as
`telegram:@acme_updates`. A person must start a chat with the bot first, because Telegram doesn't let
a bot write to someone who hasn't. Replies to the notice go to the agent that posted it. See
`WardrikTelegram.Notices`.

## Limits

- The bot reads text only. It reads the text under a photo or a file, and not the photo or the file.
- The bot doesn't show the surfaces that an agent makes with the tool `show`.
- Telegram takes at most 20 messages a minute from a bot in one group. The bot waits as long as
  Telegram asks, then posts.

## Guides

| To | Read |
| --- | --- |
| Say who each member is in your app | `Wardrik.Chat.Identities`, [Who may do what](https://hexdocs.pm/wardrik/access.html) |
| Choose the agent that answers | `Wardrik.Chat.Agents`, [Chat apps](https://hexdocs.pm/wardrik/chat.html) |
| Decide which calls need approval | [Policies](https://hexdocs.pm/wardrik/policies.html), [Approvals](https://hexdocs.pm/wardrik/approvals.html) |
| Receive messages from a relay | `WardrikTelegram.Relay` |

## Related

- [WardrikSlack](https://hexdocs.pm/wardrik_slack) connects agents to Slack.
- [WardrikDiscord](https://hexdocs.pm/wardrik_discord) connects agents to Discord.
- [Telegram](https://docs.wardrik.tech/build/telegram/) explains how to set up Telegram in the daemon.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
