# WardrikDiscord

**Let people talk to your [Wardrik](https://hexdocs.pm/wardrik) agents in Discord.**

A person mentions the bot in a channel and the agent answers in a thread, or they send the bot a
direct message. When an agent needs approval for a call, such as a refund, it asks in the same
conversation, with Approve and Deny buttons.

The bot connects to Discord's gateway over a WebSocket, so it needs no public address. One bot
serves every server it's added to. To set it up, make a Discord app, and then add the channel to
your runtime.

## Make the Discord app

1. At [discord.com/developers/applications](https://discord.com/developers/applications), choose
   **New Application**.
2. On the **Bot** page, choose **Reset Token** and copy the token. This is `token`.
3. On the same page, turn on **Message Content Intent**. Without it, the bot reads only messages
   that mention it and direct messages. Set `message_content: false` if you leave it off.
4. On the **Installation** page, set **Install Link** to **None**, and on the **Bot** page turn off
   **Public Bot**, so only you can add the bot to a server.
5. Add the bot to a server with the link `WardrikDiscord.check/1` returns. It asks for the
   permissions the bot uses: to see channels and read their history, send messages, start threads
   and post in them, and add reactions.

Discord sends the bot each server's events over one connection. In a cluster, one node holds the
connection, and another takes over when that node goes down.

## Set up

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_discord, "~> 0.1.0"}
  ]
end
```

In `config/runtime.exs`:

```elixir
config :my_app, MyApp.AgentRuntime,
  channels: [
    discord:
      {WardrikDiscord,
       token: System.fetch_env!("DISCORD_BOT_TOKEN"),
       owner: "acme",
       identities: {MyApp.ChatMembers, []}}
  ]
```

See `Wardrik.Chat` for `identities`, rooms, threads and approvals, and `WardrikDiscord` for every
option. A Discord member's ID is the number Discord shows under **Copy User ID** with Developer
Mode on.

List the channel in an agent's definition:

```elixir
scope = MyApp.AgentRuntime.as("maria")

Wardrik.Agent.define(scope, "acme/assistant",
  model: "anthropic:claude-haiku-4-5",
  channels: ["discord"]
)
```

Then mention the bot in a Discord channel. When only one agent lists the channel, it answers there
at once. When several do, the bot asks which one should.

## Where agents answer

- In a server's channels, an agent answers each message that mentions the bot, in a thread
  started from that message. A button has it answer every message in the channel instead.
- In a thread, it answers each reply. Replies don't need to mention the bot when Message Content
  Intent is on.
- In direct messages to the bot, the agent the channel's `:agents` names answers. A member's
  direct messages are one conversation.

## Slash commands

Each of Wardrik's operations is a slash command, such as `/agents list` and
`/connections connect`. A command runs as the member who used it, through `Wardrik.run/3`, and
only they see its answer. `/help` says what the bot does.
See `WardrikDiscord.Commands`.

## Notices

Post to a channel when an agent finishes, fails or waits on someone:

```elixir
Wardrik.Agent.define(scope, "acme/digest",
  model: "anthropic:claude-haiku-4-5",
  notify: %{to: ["discord:#updates"], on: ["finished", "failed"]}
)
```

- `#updates` is the channel of that name in the servers the bot is in. Give the channel's ID
  instead when two servers have a channel of the same name.
- Mentions after the channel ping people with the notice: `discord:#ops @here @Oncall`. See
  `WardrikDiscord.Notices`.
- Replies in the notice's thread, and replies made with Discord's **Reply** on the notice, go to
  the agent that posted it.

## Scale

A gateway connection carries up to 2,500 servers. A bot in more servers needs sharding, which this
package doesn't do yet.

## Guides

| To | Read |
| --- | --- |
| Say who each member is in your app | `Wardrik.Chat.Identities`, [Who may do what](https://hexdocs.pm/wardrik/access.html) |
| Choose the agent that answers | `Wardrik.Chat.Agents`, [Chat apps](https://hexdocs.pm/wardrik/chat.html) |
| Decide which calls need approval | [Policies](https://hexdocs.pm/wardrik/policies.html), [Approvals](https://hexdocs.pm/wardrik/approvals.html) |
| Receive events from a relay | `WardrikDiscord.Relay` |

## Related

- [WardrikSlack](https://hexdocs.pm/wardrik_slack) connects agents to Slack.
- [WardrikTelegram](https://hexdocs.pm/wardrik_telegram) connects agents to Telegram.
- [Discord](https://docs.wardrik.tech/build/discord/) explains how to set up Discord in the daemon.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0
