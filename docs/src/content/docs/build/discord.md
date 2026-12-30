---
title: Discord
description: "Add a bot to your Discord servers. Agents answer in threads and direct messages, and post Approve and Deny buttons for calls that need approval."
---

Add a bot to your Discord servers. Agents answer in threads and direct messages, and ask there
with **Approve** and **Deny** buttons before a call they can't make alone. The bot connects to
Discord over a WebSocket, so the daemon needs no public address.

One bot serves every server you add it to. Give each daemon its own bot: Discord sends a bot's
events to one connection only.

## Set up

1. At [discord.com/developers/applications](https://discord.com/developers/applications), choose
   **New Application** and give it a name.
2. On the **Bot** page, choose **Reset Token** and copy the token. On the same page, turn on
   **Message Content Intent**.
3. On the **Installation** page, set **Install Link** to **None**. Then, on the **Bot** page, turn
   off **Public Bot**, so that only you can add the bot to a server.
4. Store the token:

   ```sh
   echo "..." | wardrik vault put DISCORD_BOT_TOKEN --for api_key
   ```

5. Add the channel to `config.yaml`. Put your own Discord user ID in `members`, and your user in
   place of `user:acme/@jon`:

   ```yaml title="~/.config/wardrik/config.yaml"
   channels:
     discord:
       type: discord
       token: ${DISCORD_BOT_TOKEN}
       members: {"123456789012345678": user:acme/@jon}
       direct: {agent: assistant, per: member}
   ```

6. Give your user a role in the agent's org, in the same file. Without a role, the bot says that
   you can't use the agent. An agent in `agents/` belongs to the org `default`, unless `org` in
   `config.yaml` names another org:

   ```yaml
   bindings:
     - {org: default, role: operator, subjects: [user:acme/@jon]}
   ```

7. Restart the daemon, and check the channel:

   ```sh
   wardrik restart
   wardrik doctor
   ```

   The doctor prints a link that adds the bot to a server. Open it, and choose the server.
8. List the channel in the agent's file:

   ```yaml
   channels: [discord]
   ```

9. In a channel of the server, mention the bot: `@Wardrik what's on my plate today?`

- To copy a user ID, turn on **Developer Mode** under **User Settings › Advanced** in Discord,
  then right-click the user and choose **Copy User ID**. Quote the ID in `config.yaml`.
- The link asks for the permissions the bot uses: to see channels and read their history, send
  messages, start threads and post in them, and add reactions. It also adds the bot's slash
  commands.
- When the bot joins a server, it posts what it does in the server's system channel, or in its
  first text channel when it has none.
- `discord` is the channel's name in `config.yaml`: lower-case letters, digits and `-`.
- See all settings in [config.yaml › channels](/reference/config/#channels).

## Members

Map Discord members to Wardrik users to control access. Each member uses the mapped user's
permissions. See [built-in rules](/run/orgs/#built-in-rules).

- `members` maps a Discord user ID to a user.
- Discord doesn't share members' email addresses, so `domains` matches nobody in Discord.
- Unmapped members receive an access-denied message directing them to an admin.

## In a channel

> 👋 **assistant** answers here now.
> `[Answer every message]` `[Use another agent]` `[Stop answering here]`

- The first time someone mentions the bot in a channel, the bot binds an agent to it. With one
  agent available, that agent answers the message at once. With several, the bot posts a menu to
  choose one from. With none, the bot explains how to make an agent available.
- The agent answers when mentioned. **Answer every message** makes it answer each message, in a
  thread of its own.
- A channel is available to the deployment's org, unless [`orgs`](/reference/config/#orgs)
  assigns it to another.

## Threads

> **maria:** @Wardrik how much Barolo is left? 👀
> ↳ **how much Barolo is left?**
> **Wardrik:** Two cases, both 2019.

- The agent answers in a thread that starts from the message it answers. Replies in the thread
  need no mention.
- Each thread is a conversation, such as `conversation: "discord.app.1109.1234"`. Threads share
  the agent's definition and [files](/concepts/files-and-memory/).
- 👀 means the agent received the message. ✅ means it replied.
- While the agent works, one message in the thread lists its steps, and the bot shows as typing.
  The reply follows that message.
- Each reply has thumbs up and down buttons, and buttons for the questions the run suggests. Each
  thumbs press is recorded as a [`wardrik.run.rated`](/reference/events/) event in the
  conversation's log. The agent doesn't see the rating.
- To post notices in a channel, set `notify: "discord:#updates"`. See
  [Send notifications](/build/notices/). `#updates` is the channel of that name in the servers the
  bot is in. Give the channel's ID instead when two servers have a channel of the same name.
- When someone replies in a notice's thread, or uses Discord's **Reply** on the notice, the agent
  that sent the notice answers in the notice's thread.
- To ping people with a notice, name them after the channel, separated by spaces:
  `notify: "discord:#ops @Oncall"`. `@here` pings everyone online in the channel, `@everyone`
  everyone in it, `@123456789012345678` that user, and `@Oncall` the role of that name in the
  channel's server. Nothing else the bot posts pings anyone, even when an agent writes
  `@everyone`.

## Slash commands

The deployment's operations are slash commands. Type `/` in Discord to see them.

| Command | Does |
| ------- | ---- |
| `/help` | Says what the bot does |
| `/agents list` | Lists the agents you can reach |
| `/interrupts list` | Lists the calls waiting on someone |
| `/connections list` | Lists the accounts you can connect |
| `/connections connect provider:github` | Starts a sign-in, with a button that opens it |
| `/agent read agent:acme/triage` | Shows an agent's state |
| `/agent-trigger set` | Sets an agent's trigger |

- Each operation's subject is a command, and its verb is a subcommand. A verb
  of two words moves its first word to the command:
  `agent.trigger_set` is `/agent-trigger set`.
- A command runs as the member who used it, so it does only what their user may do. Only they see
  its answer.
- A list of plain values takes them separated by commas. Any other list, or an object, takes
  JSON.
- Operations that stream, such as an agent's events, aren't commands.
- The bot registers its commands each time they change, and Discord shows them within a few
  minutes. A server the bot joined before it had commands needs the bot added again, with the link
  that `wardrik doctor` prints.

## Surfaces

A surface, a small UI that an agent shows with its tool `show`, posts in its thread as one message.
When the agent changes the surface, the message changes.

- Text, tables, charts and labeled values show as the message's text, and images under it.
- A choice shows as a menu. A checkbox shows as a menu of Yes and No.
- Text, number and date inputs show their values, and **Fill in** opens a form to change them.
- A button sends the agent what was chosen and filled in. The
  thread shows who clicked what.
- A message holds at most five rows of menus and buttons, so a larger surface loses its last
  rows.

## Direct messages

`direct: {agent: assistant, per: member}` gives each member an agent of their own, made from
`assistant`, to answer their direct messages to the bot. A member's direct messages with the bot are
one conversation, which the agent answers without a mention. See
[An agent per member](/build/slack/#an-agent-per-member).

To share one agent and its files with everyone, set `direct: assistant`. See
[One agent for everyone](/build/slack/#one-agent-for-everyone).

## Approvals

A pending call shows its tool, the policy message and its arguments, with **Approve**, **Deny**,
**Approve with a note** and **Deny with a note**. A note button opens a form for the note. For a
call that asks the member to type a phrase, such as "DO IT!", **Approve** opens a form for the
phrase and a note instead. A call
that waits on a sign-in shows **Show link**, which gives only the member who pressed it a
**Sign in** button. The call goes on once they've signed in. Once
resolved, the buttons are replaced with the result:

> -# Denied `deploy` by @jon: Deploy to staging first, and show me the diff.

The member who started the turn can always approve its calls. Anyone else needs a binding. See
[Who approves](/build/slack/#who-approves).

## Without Message Content Intent

Without the intent, the bot reads only messages that mention it and direct messages. Set
`message_content: false` on the channel, or the gateway refuses the bot's connection:

```yaml
channels:
  discord:
    type: discord
    token: ${DISCORD_BOT_TOKEN}
    message_content: false
```

Replies in a thread then need a mention, and **Answer every message** answers only mentions.

## The bot doesn't reply

- `wardrik doctor` verifies the token with Discord.
- `wardrik logs` shows why the gateway closed. "it refused the bot's token" means the token was
  reset. "the app may not read message text" means **Message Content Intent** is off.
- Check that the bot can see the channel, and send messages and start threads in it.
- If a member is denied access, add their user ID to `members`.
