# Changelog

## Unreleased

## 0.1.5 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.4 (2026-12-28)

- For a call that asks for a phrase, Approve opens a form where the person types the phrase, and a
  note if they like. The call has no Approve with a note.

## 0.1.3 (2026-12-26)

- A slash command's answer shows an agent by its display name, with its ID.

## 0.1.2 (2026-12-24)

- A mention of the role that Discord gives the bot in a server counts as a mention of the bot,
  because Discord offers both under the bot's name.

## 0.1.1 (2026-12-24)

- With `signing_secret`, a Discord channel takes Discord's events from a relay over HTTP, at
  `/v1/channels/NAME/events`, in place of the gateway, and registers its slash commands in each
  server the relay sends it. `api_url` sets where the bot calls Discord's API. A relay can share
  one bot among many deployments this way.

## 0.1.0 (2026-12-23)

- Agents answer in Discord: in a server's channels, in threads started from the messages they
  answer, and in direct messages to the bot.
- Mentioning the bot in a channel binds it to an agent. Buttons have the agent answer every
  message there, switch agents, or stop.
- A call that needs approval waits in its thread with Approve and Deny, and buttons that approve
  or deny with a note. **Show link** on a call that waits on a sign-in gives a **Sign in** button,
  with the code for a device sign-in.
- A run's steps show in one message, edited as it goes. A reply has thumbs up and down buttons,
  and buttons for the questions the run suggested.
- A surface an agent shows with `show` posts in its thread as one message, which changes when
  the agent changes the surface. Choices are menus, and **Fill in** opens a form for text,
  numbers and dates. A button sends the agent what was chosen and filled in.
- The deployment's operations are slash commands, such as `/agents list` and
  `/connections connect`. Each runs as the member who used it, and only they see its answer.
- The bot welcomes a server it joins with what it does, and `/help` says it again.
- Notices post in a channel named by ID or `#name`, and replies to them go to their agent. A
  notice pings what its room names after the channel: `@here`, `@everyone`, a user's ID or a
  role's name, as in `discord:#ops @Oncall`. Nothing else the bot posts pings anyone.
- The bot connects to Discord's gateway, resumes its session after a drop, and holds one
  connection across a cluster.
