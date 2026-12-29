# Changelog

## Unreleased

## 0.1.7 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.6 (2026-12-29)

- The documentation starts with what the package does, without a notice about incomplete examples.

## 0.1.5 (2026-12-28)

- A call that asks for a phrase shows a box for it above the note box. Approve sends the phrase, and
  a press without it tells only the presser which phrase to type.

## 0.1.4 (2026-12-23)

- `WardrikSlack.describe/1` says how a channel takes Slack's events, or that it takes none.

## 0.1.3 (2026-12-22)

- A `ChoicePicker` without a `variant` takes one option, as A2UI says, and a `filterable` one is
  a menu, which Slack filters as the person types. Before, a picker without a `variant` took
  several.

## 0.1.2 (2026-12-21)

- A surface's `Table` shows in Slack as fixed-width rows, at most 20, with a link to the
  dashboard for the rest, and a `KeyValue` as a section's fields.
- Text that an agent, a tool or a person wrote is escaped before it joins Slack's formatted text:
  notices, calls waiting for a decision, decision notes, next steps, errors and the Home tab. An
  agent that writes `<!here>` can't mention the whole channel, and a link it writes in Slack's
  syntax shows as text.
- An input whose value isn't bound to the data model shows a list value as its items, separated by
  commas, and an empty one as a dash.
- A surface that an agent shows appears in the thread as one message, and showing it again changes
  that message. Text, images, layouts, buttons, inputs and charts each have a Slack form. A chart
  shows its title, each series' latest value and a link to the conversation on the dashboard. A
  slider is a number input bounded to its range.
- A click on a surface's button sends the button's action, with what the person entered in the
  message's inputs, to the agent, and says in the thread who clicked what. A click that fails its
  checks is shown to the person alone.

## 0.1.1 (2026-12-20)

- The Home tab reads which conversations wait for a decision from `conversations.list`.
- The Home tab shows the title of the conversation each waiting call is in, and lists the
  member's ten most recent conversations by title, each linked to its thread in Slack.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik` 0.1.0.

## 0.1.0-rc.11 (2026-12-09)

- Requires `wardrik` 0.1.0-rc.29.

## 0.1.0-rc.10 (2026-12-02)

- When someone replies to a notice, in a channel or a direct message, the agent that sent the
  notice answers. The reply needs no mention. Slack no longer reads the thread's first message
  to find the notice.
- Sign-in and installation errors are in plain words.
- Requires `wardrik` 0.1.0-rc.24.

## 0.1.0-rc.9 (2026-11-25)

- While an agent works, the thread streams each step of the run with Slack's agent streaming.
  Where streaming isn't available, one message is edited instead.
- Each reply has thumbs up and down buttons, recorded with `Wardrik.Chat.rate/2`.
- Slack's agent experience: opening the Messages tab suggests the channel's prompts, and Stop
  stops the run. The app's manifest needs `agent_view`, the `assistant:write` scope, and the
  `app_home_opened` and `agent_session_stopped` events.
- A reply shows the questions its run suggested: as buttons under it in a channel, or as the
  Messages tab's suggested prompts in a direct message.
- The Home tab shows a member's agents and the calls waiting for a decision, each linked to its
  thread. The `home` option names your own page, or `false` to leave the tab alone. The
  manifest needs `home_tab_enabled: true`.
- Requires `wardrik` 0.1.0-rc.23.

## 0.1.0-rc.8 (2026-11-19)

- Notices name the agent by its display name, with its ID in small text under it. Each carries
  the notice's JSON payload as Slack message metadata.
- A reply in a thread brings the thread's first message, and its notice payload, to the agent.
- Requires `wardrik` 0.1.0-rc.20.

## 0.1.0-rc.7 (2026-11-19)

- Direct messages to the app (`im`) are taken as direct, for the channel's `:direct`. Group DMs
  are still ignored. The manifest adds `im:history`, `message.im` and a writable messages tab.
- Requires `wardrik` 0.1.0-rc.19.

## 0.1.0-rc.6 (2026-11-16)

- **Upgrading:** functions are named for what they do. `WardrikSlack.Install.installed/3` is
  `complete_install/3`; in `WardrikSlack.Messages`, `answered` and `stopped` are `mark_answered`
  and `mark_stopped`; `WardrikSlack.Rooms.shown/1` is `get_display_name/1`;
  `WardrikSlack.Waiting.asked/1` is `describe_asks/1`.
- Requires `wardrik` 0.1.0-rc.17.

## 0.1.0-rc.5 (2026-11-12)

- Requires `wardrik` 0.1.0-rc.11 in place of `wardrik_channel`, which it took in. The chat kit is
  `Wardrik.Chat`.

## 0.1.0-rc.4 (2026-11-06)

- A member carries the email address Slack holds for them, unless they're from another
  workspace. The app asks for the `users:read.email` scope again; reinstall it to grant it.
- A button press looks up who pressed it with `users.info`, as a message does.
- Requires `wardrik_channel` 0.1.0-rc.4.

## 0.1.0-rc.3 (2026-11-04)

- A notice for a turn in one of the workspace's threads isn't posted: the thread already shows
  the turn's answer, approvals and failure. The skip is logged with its reason.
- Requires `wardrik_channel` 0.1.0-rc.3.

## 0.1.0-rc.2 (2026-11-02)

- `WardrikSlack.schema/0`: the options it takes beyond `WardrikChannel`'s, checked as the channel
  starts and documented from the schema.

### Breaking

- Each thread is its own conversation of the room's agent. `WardrikSlack.Messages.event/3`
  returns `{:asked, {agent, conversation}}`.
- A waiting call's buttons hold the agent and the conversation apart. Buttons posted by rc.1 are
  ignored.
- Slack members act as the users `identities:` gives. Your authorizer decides what they may do,
  including who may approve.
- No approvers: `WardrikSlack.Approvers`, `include?/2`, direct messages to approvers, and the
  `users:read.email` scope are gone. A waiting call is asked in its thread.
  `WardrikSlack.Waiting.message/1` and `WardrikSlack.Notices.message/1` take only the calls or
  notice.
- `WardrikSlack.Rooms.shown/1` shows an offer's display name, or else its agent's ID.
- A notice posts in the workspace the agent's resolver gives.
- Implements the rc.2 `WardrikChannel` and `Wardrik.Channel` callbacks.
- `WardrikSlack.API.post/2` and `read/2` take the method, then `:token`, `:body` or `:params`, and
  `:req_options`. `WardrikSlack.Blocks.button/2` takes the label, then `:action_id`, `:value` and
  `:style`.

## 0.1.0-rc.1 (2026-10-30)

- A `WardrikChannel` adapter for a Slack app: agents answer mentions in threads, and replies in
  them, as the person who wrote.
- Events and buttons over HTTP, signed with the app's signing secret, or over Socket Mode with an
  app-level token, for testing with no public address.
- Rooms bound as the app is invited, with buttons to answer every message, switch agents, or stop.
- Waiting calls posted with their arguments, a note box, and Approve and Deny, or Show link for a
  sign-in. Approvers named by handle, email or member ID are each asked in the app's Messages tab,
  with a link to the thread, which says who it waits on. Where none can be reached, the thread asks.
- :eyes: on what an agent takes, :white_check_mark: once it's answered, and the agent's status in
  its thread while it works.
- One app in many workspaces, added through Slack's OAuth with `WardrikSlack.Install`.
