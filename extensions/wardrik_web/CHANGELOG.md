# Changelog

## Unreleased

## 0.1.37 (2027-01-01)

- When an agent asks for a secret with its tool `secret_request`, the chat shows a form where the person
  types the value. The value is saved as the person and never reaches the agent or the conversation. The
  agent gets a message that the secret is saved, and goes on with its work. See `WardrikWeb.SecretForm`.
- An agent's Events, Runs and Conversations tabs show 100 entries on a page, and the buttons "Show older"
  and "Show newer" move between the pages. The Events tab showed only the newest 100 events, the
  Conversations tab showed only the latest 500 conversations, and the Runs tab showed every run at once.
- The Audit page moves between pages of 100 entries with the same buttons. "Show older" added the older
  entries below the others.
- The Nodes page shows disks smaller than 1 GB, such as a small volume that holds the store. The page left
  these disks out, so a full volume didn't appear. Small system mounts, such as `/dev/shm`, stay hidden.
- The Nodes page shows its numbers in the cards, charts and tables that newer pages use. Each chart of
  the last five minutes has axes, and a table of its points.
- A chart in an agent's answer no longer fails when a series has one point, or points less than 4 ms
  apart. A chart that covers ten minutes or less shows seconds on its time axis.
- A click anywhere on the title row of a panel that folds in a form opens the panel. In panels for nested
  settings, only the arrow opened the panel. The titles of all these panels have the same weight.
- The message box on the Chat page sits at the bottom of the window. There was an empty strip below the box.
- The label of an idle agent is grey. The label was green, which also marks a run that completed.

## 0.1.36 (2026-12-29)

- An agent's Events tab shows the agent's newest 100 events. It showed the last events of the oldest 500,
  so an agent with more events never showed new ones.
- An agent's page covers all of the agent's conversations, such as those that a webhook trigger starts.
  The Events tab lists their events and links each one to its conversation. The page also updates when
  a conversation changes. The Now card shows the status, the queue and the last activity
  across the conversations, and links to those that run or wait for a person.
- The links to a run open the run when it belongs to another conversation. The page said that the run was
  no longer in the conversation.

## 0.1.35 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.34 (2026-12-28)

- The Settings page shows and saves `services`, the HTTP services that answer tools for every agent.
- `wardrik_web` no longer pins `mdex_core` to 0.2. It requires `mdex_native` 0.5.1, which compiles with
  `mdex_core` 0.3.

## 0.1.33 (2026-12-28)

- A new install compiles again. `wardrik_web` now requires `mdex_core` 0.2, because `mdex_native`
  0.5.0, its newest release, doesn't compile with `mdex_core` 0.3.0. If your app's `mix.lock`
  already holds `mdex_core` 0.3.0, run `mix deps.update wardrik_web mdex_core`.

## 0.1.32 (2026-12-28)

- The pages that group items show the groups as sections of one card, and a person can fold each
  section: the settings, Knowledge, Policies, Workflows, Operations and Nodes pages, an agent's
  Knowledge tab, and a workflow's stats. Each section shows how many items it has, and the browser
  remembers which sections are folded. The Knowledge page lists the files of every owner.
- `WardrikWeb.SectionCard` renders the card, its sections and their tables on an app's own pages.
- The Workflows page lists every owner's workflows in one table. A workflow opens on a view of its
  own: its jobs and facts, then its runs, then its file. Run workflow opens the form for a run's
  inputs.
- The Workflows page writes a workflow's file in the order that people write one: the triggers
  first, then each job after the jobs that it needs, and each step's `id` and `name` first.
- A long status or duration stays inside its job's box in a workflow's graph.

## 0.1.31 (2026-12-28)

- The Workflows page opens for a daemon that runs the previous release, such as while a host
  upgrades its daemons. The page leaves out the job graph, run titles and secret checks that the
  daemon doesn't send, and shows each run's ID in place of its title.
- A `WardrikWeb.Workflows` module without `base_url/2` compiles without a warning again, so an app
  that builds with warnings as errors still builds.
- The files beside an agent's page and on the Knowledge page list AGENTS.md first, then the other
  files, the most recently written first. They were in order of path.

## 0.1.30 (2026-12-28)

- The Workflows, Policies, Knowledge and settings pages list every owner's items in sections, the
  signed-in person ("Me") first, then the orgs, then the whole deployment, each with who can use
  its items. The owner menu is gone from those pages: a new item has a "Save for" menu. An owner
  whose items can't be listed shows why above the list. Items from the configuration show only
  under the whole deployment. The router's new `:owner_names` option names each org.
- The Workflows page draws a workflow's jobs as a graph before any run, with each job's steps and
  its `if` condition. A workflow with a webhook shows the webhook's URL with a Copy button.
  `WardrikWeb.Workflows` has a new callback, `base_url/2`, the address that services reach the
  Wardrik at.
- Deprecated: A `WardrikWeb.Workflows` module without `base_url/2` still works, and the Workflows
  page shows each webhook's path without an address. The router logs a warning when it compiles.
  Define `base_url/2` to show the whole URL. A later 0.x release requires `base_url/2`.
- A send-back's label says how many times the job may run, until the run sends work back. A job
  that waits has a grey dot.
- A workflow run opens on a view of its own, titled with the run's title, with a row that says who
  or what started it, its status, how long it took and its ID. The runs list shows each run's
  title.
- A workflow's summary says who owns it, whom its runs act for, and whether each secret that it
  reads is found. A missing secret says where a secret of that name is saved instead, and links to
  the Secrets page.
- A workflow's graph scrolls and zooms: a wide graph opens zoomed out as far as its text stays
  readable, the buttons above it zoom in, zoom out and fit it, Ctrl and the mouse wheel zoom, and
  dragging the background scrolls it. A run's page lists its jobs beside the graph, and hides the
  list of workflows while the run is open.

## 0.1.29 (2026-12-28)

- A call that asks for a phrase shows a box for it on the approval card, in the timeline, on the
  Approvals page and on an agent's Waiting tab. Approve sends the phrase.
- The Secrets page introduces its examples with "such as".
- On a phone, the tabs of an agent's page wrap into even columns, so every tab shows without scrolling
  sideways.

## 0.1.28 (2026-12-27)

- The Audit page lists each approval and denial of a waiting call, with the decision beside its type.
- The Triggers table fits inside its card. One Schedule column shows each trigger's kind and when it
  runs, a feed shows its host and the last part of its path, a webhook trigger's next run says
  "on request", and Edit, Pause and Remove open from a ⋯ menu on each row.
- The Triggers table shows a one-off trigger as `once`, with its time and time zone, instead of as
  a clock trigger with an empty When.
- The trigger form has `at`, `ask_in` and `history` fields. Before, saving an edited trigger dropped
  those settings, and you couldn't add a one-off trigger from the dashboard.
- The Triggers table cuts a long When value, such as a feed URL, short with an ellipsis and shows the
  whole value when you hover over it, so the table stays inside its card.

## 0.1.27 (2026-12-26)

- The chat page names the open agent and the open chat at its top, and each name opens a menu that
  switches it. The chat menu searches the person's chats and shows each chat's agent. The sidebar no
  longer lists chats and agents, so the `@chats` that a `:sidebar_pages` function gets is always empty.

## 0.1.26 (2026-12-26)

- The Settings page no longer says that each saved change restarts the deployment, because a change to
  only model settings doesn't.
- The Approvals and Nodes pages, an agent's Access tab and the question before an agent is deleted
  show agents by the names that the resolver's `names/3` returns, not by ID.

## 0.1.25 (2026-12-26)

- A chat folds the agent's thinking and tool calls into one line, such as "Used 2 tools:
  github/search, notes/save", which opens to a row for each step. The answer, failed calls, surfaces
  and calls that wait for a person always show. The new attribute `:run_path` of
  `WardrikWeb.Timeline.timeline/1` adds a link from each answer to its whole run.
- A chat can copy an answer as Markdown, and every block of code has a copy button.
- A chat shows a button that scrolls to the newest message while the reader is further up.
- A message that isn't sent yet stays in the message box when the page loads again in the same
  browser tab.
- The chat page's sidebar takes less room. The recent chats and the agents are folded until a person
  opens them, each chat takes one line, and **New chat** starts a chat with the open agent.
- On a phone, the menu stays open while a person searches the chats or opens a list in it.
- The sidebar's groups are folded until a person opens them, and the group of the open page is always
  open. "Agents can use" is named "For agents", and the pages for developers have a group of their own.
- The open page in the sidebar has a plain background, without the colored line at its left edge.
- The Audit page shows the newest entries at the top. It needs a server whose `audit.list` takes `order`.

## 0.1.24 (2026-12-26)

- The sidebar lists its pages by what they are for: the work at the top, then what agents can use,
  then rules and keys, then the deployment. Every page keeps its address.
- The new router option `:sidebar_pages` replaces the sidebar's list of pages with your own function
  component, so that your app's pages and the dashboard's share one menu.
- The new router option `:topbar` shows your own function component at the right end of the bar at the
  top of narrow screens, such as a button for notifications.
- The chat beside a settings page has the chat page's Details menu, which opens the conversation on
  the full page, and the assistant's runs, files and other tabs. The button that opens this chat is
  round, with an icon.
- A settings page offers only the schema's `"examples"` that have a `"name"` as starting points. An
  example without a name showed as a blank button.
- An extension can add tabs to an agent's page with the new callback `c:WardrikWeb.Extension.tabs/2`,
  and `WardrikWeb.AgentTabs` lists the page's own tabs. An extension that doesn't
  `use WardrikWeb.Extension` must define `tabs/2`.

## 0.1.23 (2026-12-24)

- The Computers page offers "Give an agent a computer" in the chat beside it, so a person gives an
  agent a computer with one click, and the assistant adds the computer to the agent's tools.

## 0.1.22 (2026-12-24)

- A settings page offers the schema's `"examples"` as starting points: **Start from** fills in the
  form with one. A `WardrikWeb.Settings` can give each item a test with the new optional
  `c:WardrikWeb.Settings.test_label/1` and `c:WardrikWeb.Settings.test/4`. The page runs the test
  when a person presses the item's button and after it saves the item.

## 0.1.21 (2026-12-24)

- Pages show times in the deployment's time zone, which a resolver gives with its new optional
  `c:WardrikWeb.Resolver.timezone/2`. A person whose browser is in another zone sees the zone's
  abbreviation beside each time, such as "PST", and every time's hover text names the zone in full.
- The Settings page has a field for the deployment's time zone.
- `WardrikWeb.Timeline.timeline/1`, `WardrikWeb.PageChat.drawer/1` and the event lists take
  `timezone`.

## 0.1.20 (2026-12-24)

- Each message in a chat shows the time it was sent, quietly, in the reader's own time zone: the
  time of day for today, and the date as well for an older day. The full date shows on hover.
  The timeline's run and message headers show the same time.
- A table in an answer scrolls sideways in its own box, with columns wide enough to read, and
  no longer squeezes onto a phone's screen. Long words, links and errors wrap, so nothing in a
  conversation makes the page scroll sideways.
- The chat reads a little larger, with headings sized from its text, quieter list markers and
  inline code, and more room in tables.

## 0.1.19 (2026-12-24)

- Requires `mdex` 0.16 and `mdex_native` 0.5, its parser. An app on `mdex` 0.16 without a
  parser no longer fails to show documents.

## 0.1.18 (2026-12-23)

- On a touchscreen, Enter in the message box starts a new line, and the Send button sends the
  message. On a computer, Enter still sends and Shift+Enter starts a new line. Enter no longer
  sends while an input method is still composing a word.
- The chat page has a Details menu on the message box's line, with links to the agent's runs,
  files, triggers and its other tabs. `Timeline.composer` takes the menu's links as `:link`
  slots.
- The agent page's tabs stay at the top while its runs or timeline scroll.

## 0.1.17 (2026-12-23)

- The dashboard takes `:title`, its name, which the browser's tab and the top of the sidebar show.
  It's `Dashboard` unless set.
- The pages' messages no longer name the product. They say "the deployment".
- The Approvals page shows open suggestions, which people accept or decline with a note. The
  dashboard's `suggestions` option, a `WardrikWeb.Suggestions`, gives the owners whose
  suggestions it shows.

## 0.1.16 (2026-12-22)

- The Workflows page cancels a pending run too.
- The Workflows page shows `webhook` or `schedule` as who started a run that a trigger started.
- The Workflows page shows how the workflow's last 50 runs went, in a table under the open run: for
  each job and step, how many ran, how many succeeded, the median and 95th-percentile durations,
  how often a send-back ran a job again, and an agent step's tokens and cost per run. Each box of
  the graph shows the job's median duration and how many of its runs succeeded. Each step shows
  how long it took, and an agent step its tokens and cost.
- The Workflows page follows the open run's stream, so the graph changes as soon as a job or step
  starts or ends. It no longer asks for the run every 1.5 seconds. If the stream drops, the page
  opens it again after 5 seconds.
- The Workflows page draws a run's jobs as a graph. An arrow joins each job to the jobs that it
  needs, and a dashed arrow shows where a job can send its work back to, with the times the earlier
  job has run. Each job shows its status, duration and step count, and updates while the run
  continues. Pressing a job shows its steps and logs below the graph.
- `WardrikWeb.Workflows` turns on the Workflows page. The page lists an owner's workflows, and
  you edit each workflow as YAML. The page checks the YAML as you type. You start a run with a
  form for the workflow's inputs. While a run continues, the page shows each job, step and log,
  and you can cancel the run or run its failed jobs again. The assistant beside the page explains
  the open workflow and run. When the assistant writes a workflow, the workflow appears in the
  editor, and the assistant's change is saved only when you press Save.

## 0.1.15 (2026-12-22)

- A `ChoicePicker` with `filterable` has a search box that narrows its options by label. A
  `ChoicePicker` without a `variant` takes one option, as A2UI says. Before, it took several.

## 0.1.14 (2026-12-22)

- An agent's page shows no Delete button when a file in `agents/` defines the agent. Deleting
  such an agent only failed; the file is what removes it.
- The Settings, Nodes and Health pages have the chat with the assistant. The assistant there
  answers questions about what the page shows, such as why a health check failed or which agents
  use the most memory. Each page tells the assistant its values: the settings, each node's
  resource use and the agents that use the most memory, or each check with what it found and the
  secrets that are missing. `WardrikWeb.PageChat.drawer/1` takes a `hint`, the line that the chat
  shows before anyone writes, and `WardrikWeb.PageChat.describe_list/2` writes a list of lines
  under a title for a page's context.

## 0.1.13 (2026-12-22)

- Deleting, removing, clearing, disconnecting and stopping a tool call ask first, in a dialog that
  names what is lost. Before, the dashboard's script ignored `data-confirm`, so they happened at
  once. A button with `data-confirm` opens the dialog.
- The Knowledge, Policies and Connections pages have the chat with the assistant too. Each tells
  the assistant what the page shows. `WardrikWeb.PageChat.attach/2` adds the chat to a page.
- The chat beside a settings page stays at its newest message while the answer grows, until the
  person scrolls up. Before, it followed the window, so it stayed where it was, and opening a
  settings page scrolled the page to its end.

## 0.1.12 (2026-12-21)

- A surface draws each `Icon` as its Material Symbols shape, in place of a text symbol, and draws
  an `Icon` whose name is an `svgPath` as that path.
- A surface draws a `Table` as a table whose rows follow the data model, and a `KeyValue` as
  labels beside their values.
- An agent's Conversations tab shows "Private conversation" for a conversation that is private to
  someone else, and opens its runs.
- On a wide screen, each page sits in the middle of the space beside the sidebar. Before, it kept
  to the left and left a wide gap on the right.
- The router's `assistant` option, a `{module, function}`, finds the agent that a person chats
  with beside the settings pages. A button at the lower right opens the chat, which slides in from
  the right and offers prompts for the page. Each message tells the agent what the page shows, and each new chat is its
  own conversation, titled by what the person wrote.
- A `WardrikWeb.Settings` can name its `save_tool/1`. When the assistant calls that tool, the
  page's form shows that it is working, fills in from the call, waits for the person's Save when
  the call needs approval, and shows the error or the saved item.
- The Settings page opens when config.yaml sets a list of names, such as `defaults.tools`. Before,
  it failed to open.
- A call that waits for a person says what it waits for: approval to use a tool, to call the
  model or to go over a budget, or word on whether to run a call lost in a crash again. Before,
  each one said it waited for approval to use a tool.

## 0.1.11 (2026-12-20)

- The chat sidebar lists your recent chats across agents by title, with a search box, followed by
  the agents. Each agent has a button that starts a new chat with it. Opening Chat returns you to
  the chat you wrote in last.
- The Approvals and Nodes pages show conversations by title.
- The Agents page lists each agent once, with a count of its conversations. The chat page and the
  agent's Conversations tab list conversations by title, the one with the latest message first.
- A new chat gets an ID that says nothing about when it started, such as `conv_4fq2m8x1k9d3t7wz`.
- A message sent from the chat shows once. The page sends it under an ID it chooses, so the agent's
  copy replaces the one shown while it was sent, where it is.
- The chat draws the surfaces that an agent shows with its tool `show`. Each surface stays at the
  step that created it, and a later step that changes it updates it there, without drawing it again
  or losing what the person entered.
- A click on a surface's button goes to the agent as its A2UI `action`, with the surface's data
  model if the surface sets `sendDataModel`, and the chat shows the button's `userMessage`. The page
  now gets `{WardrikWeb.Surface, message, data_model}`.
- `WardrikWeb.Surface` also draws Wardrik's A2UI catalog, whose `Chart` shows values over time as
  lines, filled areas or bars. The chart is SVG drawn on the server, keeps its colors and its place
  while points stream in, shows each time's values on hover, and lists every point in a table.

## 0.1.10 (2026-12-20)

- `WardrikWeb.Surface` draws an A2UI 1.0 surface with the components of A2UI's basic catalog, as
  its messages stream in. What a person enters, and the open tab and dialog, stay in place when the
  page renders again. A click on a button with an event goes to the agent as the person's message.
- The card with a sign-in link is now an A2UI surface.
- The Settings page has fields for every default for agents, for orgs and for the workspaces that
  agents share.
- Every collapsible row in the dashboard opens and closes from anywhere on the row, and shows a
  larger arrow.
- An agent's Definition tab no longer crashes when the agent notifies through a list of routes. The
  form now picks a list field only when every item in the list fits it.
- An agent's timeline says who approved or rejected each call that waited, and shows their note or
  reason. The flash stays in view while the page scrolls, so a decision's confirmation or error is
  seen at the end of a long timeline.
- An agent's page has a Waiting calls tab, which lists the calls it waits on a person for, in every
  conversation, for approving or rejecting. Each call there and on the Approvals page says how long
  it has waited and who asked, and links to its run and its conversation.
- An agent's page has a Knowledge tab: what the agent reads before every run, the shared knowledge
  it can search, and a search over its memory and that knowledge together.

## 0.1.9 (2026-12-20)

- An agent's Access tab links each MCP server, named policy, notify target and knowledge owner to
  the settings page that manages it, when the dashboard has that page.
- An agent's node links to the Nodes page.
- An agent's runs show the last 30 days: runs, failed runs and spending per day, and the totals of
  the last 7 days.
- An agent's triggers show each trigger's last run, how many of its runs failed in a row, and a link
  to all its runs. Each run names the triggers that started it, linked to their runs.
- An agent's running calls and its events link to the run they're part of.
- An agent's page has a Conversations tab, which lists its conversations with their status, each
  linked to its timeline and its runs.
- An agent's runs cover all its conversations, unless the page is on one. Each run links to its
  conversation, and opens its steps there. It needs a Wardrik whose `agent.runs` takes
  `"all_conversations"`.
- Each run on an agent's runs opens its steps, tool calls and error under the list. It needs a
  Wardrik whose `agent.timeline` takes `"through"`.
- An agent's page opens on its runs, with their totals, instead of its timeline, and doesn't scroll
  to the bottom. The runs load sooner than the timeline, which is one click away. A link to one of
  the agent's conversations still opens on its timeline.

## 0.1.8 (2026-12-19)

- The chat page follows the timeline's stream and shows each change as it comes, instead of reading
  the newest page again after each event. It needs a Wardrik with a streaming `agent.timeline`.
- The Settings page of a Wardrik daemon has a Notify field in Agent defaults, for where agents that
  don't set `notify` send their notifications.
- A call that waits for a person to sign in shows as a card with a button to connect the account,
  in place of Approve. The button opens the sign-in page in a new tab, and the agent goes on by
  itself once the person signs in. Only the person who can sign in sees the button.
- The chat and agent pages show the newest 30 items of a conversation, and add the 30 before them
  when the reader scrolls to the top. They read only the newest items each time the conversation
  changes. `WardrikWeb.Timeline.put_timeline/2` replaces `put_items/2`, and pages call
  `agent.timeline` with `WardrikWeb.Timeline.limit_to_page/1`.
- A message the person sends shows at once, and an approval card says at once that the decision is
  being sent. The page sends both to the agent in the background. If the agent doesn't get the
  message, it goes back into the composer. `WardrikWeb.Timeline.handle_event/3` replaces
  `handle_event/4`, and pages pass it `"older"` too.

## 0.1.7 (2026-12-17)

- The owner menu on the settings, Policies and Knowledge pages says how many items each owner has,
  and calls the deployment "Whole deployment" and the signed-in person "You".
- The Model prices page offers the models that the dashboard knows, to search by name, as an agent's
  model field does. A model that isn't listed can still be typed as its ID. `WardrikWeb.Form.model_picker/1`
  renders that field for other pages.

## 0.1.6 (2026-12-17)

- A **Channels** settings page saves, edits and removes an org's or the deployment's chat apps.
- The Settings page of a Wardrik daemon has an Events section, for where agents' events are posted.
- A Computers page shows, saves and removes the computers that agents work in. Turn it on with
  `computers: {module, opts}` in the router's `:settings`, where `module` is a `WardrikWeb.Settings`.
- An APIs page shows, saves and removes the HTTP APIs that agents call. Turn it on with
  `apis: {module, opts}` in the router's `:settings`.
- The Settings page of a Wardrik daemon has a Computers section, for where computers run and where the
  files that agents share are kept.
- A form opens a saved value with the choice that has all its required fields. Before, it always opened
  an object with the first choice.
- A chat's answer stays on the page when it finishes. Before, it went away for a moment until the
  finished conversation loaded.
- A chat stays at its newest message while the reader is there, whatever makes the page grow, such as
  the message box or the calls waiting in other chats.
- A text box that the reader resized keeps its size when the page updates.
- A tool call or thinking step that the reader opened in a chat stays open while the run goes on. Each
  step updates in place instead of being drawn again.
- In the chat's sidebar, a + next to the open agent starts a new chat, and the agent's chats are
  indented under it. The full-width New chat button is gone.

## 0.1.5 (2026-12-16)

- The new `:sidebar_footer` option shows your own component at the bottom of the sidebar.
- Only the pages in the sidebar scroll. The top and the bottom stay in place.
- On a narrow screen, the top bar of a dashboard with its own `:sidebar` no longer says "operators".

## 0.1.4 (2026-12-16)

- A Knowledge page shows and edits the files that agents share. Turn it on with
  `knowledge: {module, opts}` in the router's `:settings`, where `module` is a `WardrikWeb.Knowledge`.
- People can search for an agent's model by name. Define the resolver's new optional `models/2` to list
  the models. Without it, people type the model's ID.
- People can create agents on a dashboard that shows a Wardrik daemon, if its `WardrikWeb.Deployment` defines
  the new optional `owners/2`. They choose the agent's name and owner.

## 0.1.3 (2026-12-16)

- The chat page shows the links to the other pages. The agents and their conversations are listed
  under Chat.
- The Audit page shows the names of agents, and of the people who made the changes. They come from the
  resolver's `names/3`, which now also receives people's IDs.
- The new `:deployment` option turns on two pages for a Wardrik daemon: Health runs its checks and asks
  for the secrets it needs, and Settings changes how it runs. See `WardrikWeb.Deployment`.

## 0.1.2 (2026-12-16)

- The dashboard's path can have parameters, such as `/projects/:project/agents`. The dashboard's
  links keep their values.
- The new `:sidebar` option shows your own component at the top of the sidebar.
- The new `:pause_after` option stops the updates of a page that nobody uses, so an open page
  doesn't keep a server awake. The page resumes when the person clicks or returns to it.
- If the event stream closes or the server is unavailable, the page connects again after 5 seconds.
- The Agents and Agent pages show the names that the resolver's `names/3` returns.
- An extension can add panels to the MCP servers, Secrets, Notify targets and OAuth apps pages, in
  the slots `:servers`, `:secrets`, `:notify_targets` and `:oauth_apps`.
- The agent page has a Files tab. It lists, searches, edits, adds, uploads and deletes the files in
  the agent's workspace. Markdown files show as formatted pages. Uploads need `:pubsub_server` in
  your endpoint's configuration, which new Phoenix apps have.
- Saving a setting clears the error from an earlier try.
- A Model prices page sets what models cost. Turn it on with `prices: {module, opts}` in the
  router's `:settings`, where `module` is a `WardrikWeb.Settings`. It has the slot `:prices`.
- The Nodes page shows the problems that a reload finds.
- In a form, a repeatable group shows its required fields first.

## 0.1.1 (2026-12-15)

- The chat page no longer freezes on a long conversation while an answer streams in. The timeline
  is a LiveView stream, and a tool's arguments and result are colored when you open them.
- A long answer no longer slows the page as it streams in. The page draws new text at most every
  100 ms, and renders only the block of markdown being written.
- The dashboard's pages no longer redraw themselves on every event. The audit log and
  a followed operation's events are LiveView streams, shown by the new
  `WardrikWeb.Components.event_stream/1`.
- The dashboard turns the 1Password extension off on its pages. The extension scans every element
  a page changes, which slowed a long chat. It no longer fills fields on the dashboard.
- The chat page's sidebar scrolls, shows each conversation on one line, and folds all but the 10
  newest. A thread from a channel is named by the channel and the time it started, in UTC.
- On the page that lists the agents to chat with, you can click anywhere in an agent's row.
- Breaking: `WardrikWeb.Timeline.timeline/1` takes the page's `@streams.items`. Call
  `WardrikWeb.Timeline.init/1` when the page mounts, and `put_items/2` with the items
  `agent.timeline` returns. The new `WardrikWeb.Drafts` component takes the place of the `drafts`
  and `doing` attributes.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_protocol` 0.1.0.

## 0.1.0-rc.10 (2026-12-14)

- The policy editor says at which line and column a policy's YAML stops reading, and marks
  that line with a wavy underline.
- Breaking: `WardrikWeb.Settings` has `c:put/4` in place of `add/4`, and an item's `"source"`
  of `"config"` in place of `"fixed"`. The settings pages open each item in the form that adds
  one, read-only for an item from your configuration or another owner, with "Save as new". An
  item's `"input"` gives the values the form opens with.
- The agent page opens an agent that a file defines read-only, with "Save as new agent". The new
  agent doesn't get the triggers.
- The Policies page shows extension panels under the editor, in its column, so a long list of
  policies doesn't run into them.
- A YAML or JSON block with nothing to color, such as one word, no longer freezes the page.

- The Policies page lists each policy and the agents that use it, and edits a policy as YAML. It
  checks the policy as you type and saves it through `policies.put`. A policy in Wardrik's
  `:policies` option can't be changed there, but you can save an edited copy under a new name.
  Turn it on with `settings: [policies: {module, opts}]`, where the module implements the new
  `WardrikWeb.Policies` behaviour.
- Extensions can add panels below the policy editor, in the new `:policy` slot.
- `WardrikWeb.SettingPage` has a `live` field: the LiveView that shows the page.

- The dashboard colors JSON and YAML: tool arguments and results, definitions, approvals, and
  code blocks in chat messages. It uses Prism 1.30 with its JSON and YAML grammars, about 4 KB
  gzipped, served with the dashboard's own script.
- `WardrikWeb.Components.code/1` shows a block of code. It colors JSON and YAML.

## 0.1.0-rc.9 (2026-12-13)

- The dashboard's Documentation link goes to wardrik.tech.

## 0.1.0-rc.8 (2026-12-10)

- An agent's triggers can be paused and resumed. A paused trigger shows `paused`, or
  `paused after failures`, in place of its next run.
- Requires `wardrik_protocol` 0.1.0-rc.21.

## 0.1.0-rc.7 (2026-12-09)

- An agent that crashed too often shows as `crashed`, with its last crash and a Start button.
- Requires `wardrik_protocol` 0.1.0-rc.20.

## 0.1.0-rc.6 (2026-11-16)

- **Upgrading:** `WardrikWeb.Timeline.drafted` is `add_draft`.

## 0.1.0-rc.5 (2026-11-16)

- The chat's sidebar updates while it's open, and counts each agent's and conversation's calls
  waiting for approval. The tab's title counts them too.
- A call waiting in another chat shows above the composer, as a link to it. "Notify me" turns on
  a browser notification for each new one while the tab is in the background.
- While a run goes, a line says what the agent does, such as "Using claude", and for how long.
- Approval cards ask "Allow claude/execute?" and show short arguments in line.

## 0.1.0-rc.4 (2026-11-16)

- The chat composer empties once a message is sent. A message that fails to send stays.

## 0.1.0-rc.3 (2026-11-16)

- A chat page at `/chat`: talk with an agent, start new conversations, and answer approvals in
  line. Answers render as markdown. The agent timeline shares its components.
- `c:WardrikWeb.Resolver.names/3`, optional, gives agents display names.

## 0.1.0-rc.2 (2026-11-13)

- Agents whose saved state can't be read show as `unreadable`, with the reason on the agent's
  page.

## 0.1.0-rc.1 (2026-11-11)

The first release: a LiveView dashboard for Wardrik that you mount in your Phoenix router.

* Pages for agents, agent timelines with approvals, approvals, the audit, nodes, and a form for
  every operation. The pages update while agents run.
* Forms built from each operation's schema, with groups, choices and lists in place of raw JSON.
  Fields marked `"writeOnly": true` are password fields.
* New agents, an editable definition, a Triggers tab, an Access tab, and Move and Delete. The
  Access tab shows what your app gives the agent. It needs `agent.resolved`.
* The Nodes page shows each node's resource use, with trends over the last 5 minutes and a
  tooltip on each figure, what runs on each node, the agents that use the most memory, and how
  many agents are working, idle, waiting on a person and asleep. It needs `deployment.runtime`.
* An agent's Now card shows its memory, mailbox, processes and work per second. It needs
  `agent.runtime`.
* Settings pages for MCP servers, secrets, notify targets, OAuth apps and connections. Turn each
  on with the router's `:settings` option and a `WardrikWeb.Settings` or
  `WardrikWeb.Connections` module. A page that's off says how to turn it on.
* `WardrikWeb.Resolver`, `WardrikWeb.Extension`, `use WardrikWeb.Page` for extension pages, and
  `owner_picker/1` in `WardrikWeb.Components`.
* Operations that webhooks and chat apps call are set apart.
* A menu that slides in on narrow screens, tables that stack on phones, and sections that stay
  open or closed when the page refreshes.
