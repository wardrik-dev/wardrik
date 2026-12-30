---
title: Telegram
description: "Connect a Telegram bot to your agents. Agents answer in private chats and groups, and post Approve and Deny buttons for calls that need approval."
---

Talk to your agents in Telegram. Agents answer in private chats and groups, and ask there with
**Approve** and **Deny** buttons before a call they can't make alone. The bot asks Telegram for its
messages, so the daemon needs no public address.

Give each daemon its own bot. Telegram sends a bot's messages to one place only.

## Set up

1. In Telegram, open a chat with [@BotFather](https://t.me/BotFather) and send `/newbot`. Choose a
   name, and a username that ends in `bot`. BotFather sends the bot's token.
2. Store the token:

   ```sh
   echo "..." | wardrik vault put TELEGRAM_BOT_TOKEN --for api_key
   ```

3. Add the channel to `config.yaml`. `direct` gives each member an agent
   of their own, made from `assistant`, that answers in their private chat:

   ```yaml title="~/.config/wardrik/config.yaml"
   channels:
     telegram:
       type: telegram
       token: ${TELEGRAM_BOT_TOKEN}
       direct: {agent: assistant, per: member}
   ```

4. Restart the daemon, and check the channel:

   ```sh
   wardrik restart
   wardrik doctor
   ```

   The doctor prints a link that opens a chat with the bot, and a link that adds it to a group.
5. Open the chat and press **Start**. The bot doesn't know you yet, so it answers with your Telegram
   user ID:

   > 👋 Hi! You aren't mapped to a user here. Ask an admin to add you to channels.telegram.members.
   >
   > Your Telegram user ID is `123456789`.

6. Add your user ID to the channel in `config.yaml`, with your user in place of `user:acme/@jon`.
   Quote the ID:

   ```yaml
       members: {"123456789": user:acme/@jon}
   ```

7. Give your user a role in the agent's org, in the same file. Without a role, the bot says
   that you can't use the agent. An agent in `agents/` belongs to the org `default`, unless `org` in
   `config.yaml` names another org:

   ```yaml
   bindings:
     - {org: default, role: operator, subjects: [user:acme/@jon]}
   ```

8. Run `wardrik restart`, and send the bot a message: `What's on my plate today?`

- `telegram` is the channel's name in `config.yaml`: lower-case letters, digits and `-`.
- See all settings in [config.yaml › channels](/reference/config/#channels).

## Members

Map Telegram users to Wardrik users to control access. Each member uses the mapped user's
permissions. See [built-in rules](/run/orgs/#built-in-rules).

- Anyone in Telegram can find the bot and write to it. Only the people in `members` reach an agent.
- `members` maps a Telegram user ID to a user. Someone who isn't in `members` can send the bot
  `/start` to see their user ID, and give it to an admin.
- Telegram doesn't share email addresses, so `domains` matches nobody in Telegram.

## In a private chat

`direct: {agent: assistant, per: member}` gives each member an agent of their own, made from
`assistant`, to answer their private chat with the bot. See
[An agent per member](/build/slack/#an-agent-per-member). To share one agent and its files with
everyone, set `direct: assistant`. See [One agent for everyone](/build/slack/#one-agent-for-everyone).

- A member's private chat is one conversation. The agent answers every message.
- 👀 means that the agent received the message. The mark goes away when the agent has answered.
- While the agent works, one message lists its steps. That message goes away when the reply comes.
- Each reply has thumbs up and down buttons, and buttons for the questions the run suggests. Each
  thumbs press is recorded as a [`wardrik.run.rated`](/reference/events/) event in the
  conversation's log. The agent doesn't see the rating.
- `/stop` stops what the agent is doing. `/help` says what the bot does.

## In a group

Add the bot to a group with the link that `wardrik doctor` prints. List the channel in the agent's
file to make the agent available there:

```yaml
channels: [telegram]
```

Then mention the bot, such as `@acme_helper_bot how much Barolo is left?`

> 👋 **assistant** answers here now.
> `[Answer every message]`
> `[Use another agent]` `[Stop answering here]`

- The first time someone mentions the bot in a group, the bot binds an agent to the group. With one
  agent available, that agent answers the message at once. With several, the bot posts a button for
  each, to choose one. With none, the bot explains how to make an agent available.
- Each mention starts a conversation. To go on with a conversation, use Telegram's **Reply** on any
  of its messages. A reply needs no mention.
- A group shows that the bot is typing while the agent works, and doesn't list the steps.
- To stop the agent, reply to one of its messages with `/stop`.
- When a group becomes a supergroup, Telegram gives the group a new ID. The bot binds the group
  again at the next mention.

### Answer every message

Telegram shows a bot only the messages that mention it, reply to it or start with `/`. To have an
agent answer every message in a group:

1. Make the bot an admin of the group.
2. Press **Answer every message**.

## Approvals

A pending call shows its tool, the policy message and its arguments, with **Approve**, **Deny**,
**Approve with a note** and **Deny with a note**.

- After you press a button with a note, the bot asks for the note. Reply to that message with the
  note, and the call is decided.
- For a call that asks for a phrase, such as "DO IT!", press **Approve** and reply with the phrase.
- A call that waits on a sign-in shows **Show link**. It gives only the member who pressed it a
  **Sign in** button. The call goes on once they've signed in.

Once the call is decided, the message shows the result in place of the buttons:

> *Denied by Jon: Deploy to staging first, and show me the diff.*

The member who started the turn can always approve its calls. Anyone else needs a binding. See
[Who approves](/build/slack/#who-approves).

## Notices

To post notices in Telegram, name a chat in the agent's file:

```yaml
notify: "telegram:123456789"
```

| Chat | Example |
| --- | --- |
| A person's private chat, by user ID | `telegram:123456789` |
| A group or channel, by ID | `telegram:-1001234567890` |
| A public group or channel, by username | `telegram:@acme_updates` |

- A person must press **Start** in a chat with the bot first. Telegram doesn't let a bot write to
  someone who hasn't.
- To post in a Telegram channel, make the bot an admin of the channel.
- When someone replies to a notice, the agent that sent the notice answers.

See [Send notifications](/build/notices/).

## Limits

- The agent reads text only. It reads the text under a photo or a file, and not the photo or the
  file. It can't hear voice messages.
- The bot can't show surfaces, which are the small UIs that an agent makes with its tool `show`. Open the
  conversation in the dashboard to use a surface.

## The bot doesn't reply

- `wardrik doctor` verifies the token with Telegram.
- `wardrik logs` shows why Telegram sent no messages. "Telegram refused the bot's token" means that
  the token is wrong or was revoked. "Conflict" means that something else takes the bot's messages, such as a second daemon with the
  same token.
- In a group, mention the bot by its username, or reply to one of its messages.
- If a member is denied access, add their user ID to `members`.
