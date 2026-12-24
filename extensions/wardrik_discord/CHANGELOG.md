# Changelog

## Unreleased

- The deployment's operations are slash commands, such as `/agents list` and
  `/connections connect`. Each runs as the member who used it, and only they see its answer.
- The bot welcomes a server it joins with what it does, and `/help` says it again.
- **Show link** on a call that waits on a sign-in gives a **Sign in** button, with the code for a
  device sign-in.
- The link that adds the bot asks for its slash commands too. Open it again to add them to a
  server the bot is in already.
- A notice pings what its room names after the channel: `@here`, `@everyone`, a user's ID or a
  role's name, as in `discord:#ops @Oncall`. Nothing else the bot posts pings anyone.
- The link that adds the bot asks to mention everyone, for notices that ping `@here`.
- A surface an agent shows with `show` posts in its thread as one message, which changes when
  the agent changes the surface. Choices are menus, and **Fill in** opens a form for text,
  numbers and dates. A button sends the agent what was chosen and filled in.

## 0.1.0

- Agents answer in Discord: in a server's channels, in threads started from the messages they
  answer, and in direct messages to the bot.
- Mentioning the bot in a channel binds it to an agent. Buttons have the agent answer every
  message there, switch agents, or stop.
- A call that needs approval waits in its thread with Approve and Deny, and buttons that approve
  or deny with a note.
- A run's steps show in one message, edited as it goes. A reply has thumbs up and down buttons,
  and buttons for the questions the run suggested.
- Notices post in a channel named by ID or `#name`, and replies to them go to their agent.
- The bot connects to Discord's gateway, resumes its session after a drop, and holds one
  connection across a cluster.
