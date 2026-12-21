---
title: Slack
description: "Add an agent to a Slack channel. It replies in threads, and posts Approve and Deny buttons for calls that need approval."
---

Use agents in Slack threads and review tool calls with **Approve** and **Deny** buttons.
For HTTP delivery, the daemon needs a [public HTTPS address](/run/public-address/).
For local testing, use [Socket Mode](#testing-with-socket-mode).

## Set up

1. At [api.slack.com/apps](https://api.slack.com/apps), choose **Create New App › From a
   manifest**. Paste the manifest below, with `agents.example.com` changed to the daemon's
   address. Slack will verify the URL after you start the configured daemon in step 6.
2. Choose **Install to Workspace**, then copy the **Bot User OAuth Token** (`xoxb-...`). Under
   **Basic Information › App Credentials**, copy the **Signing Secret**.
3. Store both:

   ```sh
   echo "xoxb-..." | wardrik vault put SLACK_BOT_TOKEN --for api_key
   echo "..." | wardrik vault put SLACK_SIGNING_SECRET --for signing_secret
   ```

4. Add the channel to `config.yaml`. Change `acme.com` to your email domain, and `acme` to your
   org:

   ```yaml title="~/.config/wardrik/config.yaml"
   channels:
     slack:
       type: slack
       token: ${SLACK_BOT_TOKEN}
       signing_secret: ${SLACK_SIGNING_SECRET}
       domains: {acme.com: acme}
   ```

5. Restart the daemon, and check the channel:

   ```sh
   wardrik restart
   wardrik doctor
   ```

6. In the app's **Event Subscriptions**, choose **Retry** next to the request URL.
7. List the channel in the agent's file:

   ```yaml
   channels: [slack]
   ```

8. In a Slack channel, run `/invite @Wardrik`.

```yaml title="Slack app manifest"
display_information:
  name: Wardrik
  description: Agents that answer in threads, and ask before they act.
features:
  agent_view:
    agent_description: Agents that answer here, and ask before they act.
  app_home:
    home_tab_enabled: true
    messages_tab_enabled: true
    messages_tab_read_only_enabled: false
  bot_user:
    display_name: Wardrik
    always_online: true
oauth_config:
  scopes:
    bot:
      - assistant:write
      - channels:history
      - channels:read
      - chat:write
      - chat:write.public
      - groups:history
      - groups:read
      - im:history
      - reactions:write
      - users:read
      - users:read.email
settings:
  event_subscriptions:
    request_url: https://agents.example.com/v1/channels/slack/events
    bot_events:
      - agent_session_stopped
      - app_home_opened
      - app_uninstalled
      - channel_left
      - group_left
      - member_joined_channel
      - message.channels
      - message.groups
      - message.im
      - tokens_revoked
  interactivity:
    is_enabled: true
    request_url: https://agents.example.com/v1/channels/slack/actions
  org_deploy_enabled: false
  socket_mode_enabled: false
  token_rotation_enabled: false
```

- `slack` in each URL is the channel's name in `config.yaml`: lower-case letters, digits and `-`.
- See all settings in [config.yaml › channels](/reference/config/#channels).

## Members

Map Slack members to Wardrik users to control access. Each member uses the mapped user’s
permissions. See [built-in rules](/run/orgs/#built-in-rules).

- `domains` maps an email domain to an org. `maria@acme.com` acts as `user:acme/@maria`.
- `members` maps one member ID to a user, and wins over `domains`. Copy the ID from the member's
  Slack profile (**Copy member ID**):

  ```yaml
  members: {U024BE7LH: user:admin}
  ```

- Unmapped members receive an access-denied message directing them to an admin.
- Members of other workspaces, over Slack Connect, are matched by `members` only.

## Testing with Socket Mode

Socket Mode needs no public address. It's for testing.

1. In the manifest, set `socket_mode_enabled: true` and remove both `request_url` lines.
2. Under **Basic Information › App-Level Tokens**, create a token with `connections:write`
   (`xapp-...`). Store it as `SLACK_APP_TOKEN`.
3. In `config.yaml`, set `app_token` in place of `signing_secret`:

   ```yaml
   channels:
     slack:
       type: slack
       token: ${SLACK_BOT_TOKEN}
       app_token: ${SLACK_APP_TOKEN}
       domains: {acme.com: acme}
   ```

Use a separate app for each daemon. Slack spreads an app's events across all of its connections.

## Save a Slack app while Wardrik runs

An org can connect its own Slack app without editing `config.yaml` or restarting Wardrik. Seal
the app's secrets for the org, then save the app with the names of those secrets:

```ts
import { Wardrik } from "@wardrik/sdk";

const wardrik = new Wardrik();

await wardrik.secrets.put("acme", "SLACK_BOT_TOKEN", {
  value: process.env.SLACK_BOT_TOKEN!,
  purpose: "api_key",
});
await wardrik.secrets.put("acme", "SLACK_SIGNING_SECRET", {
  value: process.env.SLACK_SIGNING_SECRET!,
  purpose: "signing_secret",
});

await wardrik.channels.put("acme", "support", {
  type: "slack",
  token: "SLACK_BOT_TOKEN",
  signing_secret: "SLACK_SIGNING_SECRET",
  domains: { "acme.com": "acme" },
});
```

From a shell, the same is:

```sh
echo "xoxb-..." | wardrik vault put SLACK_BOT_TOKEN --for api_key --org acme
echo "..." | wardrik vault put SLACK_SIGNING_SECRET --for signing_secret --org acme
wardrik channel save support --org acme --token SLACK_BOT_TOKEN \
  --signing-secret SLACK_SIGNING_SECRET --domain acme.com=acme
```

- The app starts at once. In its manifest, `support` takes the place of `slack` in each URL.
- An org's app serves that org's agents, and maps members only to people in that org. The
  deployment's app, saved with the owner `deployment`, serves every org.
- `token`, `signing_secret`, `app_token` and `client_secret` name the owner's secrets. The app reads
  each one when it uses it, so a new value takes effect at once.
- A name is the deployment's own: an org can't use a name that `config.yaml` or another org uses.
- Saving the app again restarts it with what you saved. An app that an agent lists in `channels`
  can't be removed.
- The dashboard's **Channels** page, the [HTTP API](/reference/http-api/#save-a-chat-app) and the
  assistant save apps too. Saving one needs `put` on `channel`. See [Roles](/run/orgs/).

## In a channel

> :wave: **books** answers here now.
> `[Answer every message]` `[⋯]`

- With one agent available, the agent replies when mentioned. **Answer every message** makes it
  reply to each message, in a thread of its own.
- With several agents available, the bot posts a button for each one. With none, the bot explains
  how to make an agent available.
- **⋯** has **Use another agent** and **Stop answering here**. Removing the bot also unbinds the
  channel.
- A channel is available to the deployment's org, unless [`orgs`](/reference/config/#orgs)
  assigns it to another.

## Threads

> **maria:** @Wardrik how much Barolo is left? :eyes:
> ↳ **Wardrik:** Two cases, both 2019.

- Mention the bot to start a thread. Replies in the thread need no mention.
- Each thread is a conversation, such as `conversation: "slack.T0123.C024BE91L.1696.1234"`. Threads
  share the agent's definition and [files](/concepts/files-and-memory/).
- Every channel an agent answers in shares its files and digests. To keep a private channel's
  work out of a public one, give each its own agent.
- :eyes: means the agent received the message. :white_check_mark: means it replied.
- While the agent works, one message in the thread lists its steps: each model call, with its
  reasoning under it, each tool call, and each retry with its wait. A step that runs quietly shows
  how long it has run. The reply follows that message.
- Set `reasoning: false` on the channel to leave the reasoning out.
- Each reply has thumbs up and down buttons. Each press is recorded as a
  [`wardrik.run.rated`](/reference/events/) event in the conversation's log, for later review and
  evaluations. The agent doesn't see the rating.
- Slack ends a streamed message after 10 minutes. For a longer run, and for a run started by a
  trigger or a notice, the agent lists its steps in one message and edits it as the run goes.
- To post notices in a channel, set `notify: "slack:#updates"`. See [Send notifications](/build/notices/).
- When someone replies to a notice, the agent that sent the notice answers in the notice's thread.
  The reply needs no mention, and the agent sees the notice quoted above the reply. If the person
  can't read that agent, the channel's own agent answers instead.

## Direct messages

Name the agent that answers direct messages to the app:

```yaml title="~/.config/wardrik/config.yaml"
channels:
  slack:
    type: slack
    token: ${SLACK_BOT_TOKEN}
    signing_secret: ${SLACK_SIGNING_SECRET}
    domains: {acme.com: acme}
    direct: assistant
```

- The agent answers every direct message in a new thread, without a mention. Replies in the
  thread continue that conversation.
- When someone replies to a notice in a direct message, the agent that sent the notice answers,
  as in a channel. This works even when `direct` isn't set. If the person can't read that agent,
  the `direct` agent answers instead.
- The agent runs as the member who sent the message, and only that member can approve its calls.
- Each member's threads are separate conversations, but they share the agent's files and digests,
  as channel threads do.
- The app needs the `im:history` scope and the `message.im` event, as in the manifest above. If
  the app lacks either, add it and install the app again.

### Slack's agent experience

With the `assistant:write` scope, the `agent_view` feature, and the `app_home_opened` and
`agent_session_stopped` events, as in the manifest above, Slack labels the app as an agent and
opens it from the top bar. Each conversation in its Messages tab is a direct-message thread,
answered as above.

- When a member opens the Messages tab, Slack shows up to four suggested prompts. Wardrik
  suggests its own prompts unless the channel lists others. Set `prompts: []` for none:

  ```yaml
      prompts: ["What's on my plate today?", "Summarize #support this week"]
  ```

- Slack shows a Stop button while the agent works. Only the member who asked can stop the run.
  Anyone else who presses it gets a message saying so, and the run continues.
- Slack can't switch an app back from `agent_view`. An app that uses `assistant_view` instead
  needs the `assistant_thread_started` event to show its prompts.

### Home tab

The app's Home tab lists the agents a member can use in Slack, what each agent is doing, and the
calls waiting for a decision. Each call shows the title of its conversation, and links to the
thread where a person can approve or deny it. The tab also lists the member's ten most recent
conversations with those agents by title, and links each one held in Slack to its thread. The tab
is current each time the member opens it, and shows only what the member may read.

The Home tab needs `home_tab_enabled: true` and the `app_home_opened` event, as in the manifest
above.

### An agent per member

Give each member an agent of their own, made from the one `direct` names:

```yaml
    direct: {agent: assistant, per: member}
```

- When Ana sends her first direct message, the daemon creates the agent `assistant.ana`, owned by
  Ana. Her later messages go to that agent.
- A member's agent has `assistant`'s instructions, tools and policy, but not its triggers or
  notices. Its files and digests belong to that member alone.
- `wardrik reload` redefines every member's agent from `assistant.md`. A change to the file, such
  as a removed tool, reaches every member's agent.
- If `assistant.md` is removed, the members' agents keep their last definition.
- To start over for a member, forget the member's agent. The member's next message creates a new
  one.
- `assistant` itself answers members that aren't people, such as `user:admin`.

## Approvals

A pending call shows its tool, the policy message and its arguments, with **Approve**, **Deny**
and a note field. Once resolved, the buttons are replaced with the result:

> Denied `deploy` by @jon: Deploy to staging first, and show me the diff.

## Who approves

The member who started the turn can always approve its calls. Anyone else needs a binding (see
[Who can approve](/concepts/approvals/#who-can-approve)):

```yaml title="~/.config/wardrik/config.yaml"
roles:
  approver: {rules: [{verbs: [approve, deny, decide], kinds: [agent], names: [books]}]}
bindings:
  - {org: acme, role: approver, subjects: [user:acme/@maria]}
```

Scheduled and webhook-triggered turns have no initiating Slack member. Use a CLI admin approval
or grant an approver role to the Slack users who should review them.

## The app doesn't reply

If the app was invited while the daemon was down, `/remove @Wardrik` and invite it again. Then
check:

- **Event Subscriptions** has **Enable Events** on, and shows the request URL as verified;
- the request URLs under **Event Subscriptions** and **Interactivity & Shortcuts** are the
  daemon's, not `agents.example.com`, and each page's changes are saved;
- `wardrik doctor` verifies the tokens with Slack;
- `wardrik logs`.

If a member is denied access, check their Slack email domain or add their member ID to `members`.
