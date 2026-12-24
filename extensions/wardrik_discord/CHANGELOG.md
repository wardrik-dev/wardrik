# Changelog

## Unreleased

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
