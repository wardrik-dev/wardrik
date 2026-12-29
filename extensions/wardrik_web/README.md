# WardrikWeb

**A dashboard for your [Wardrik](https://hexdocs.pm/wardrik) agents, inside your Phoenix app.**

You add it to your router with one line, and it uses the users that your app already has. With the
dashboard you can:

- Chat with your agents.
- See all your agents and what they are doing.
- Approve or reject tool calls.
- Edit an agent's definition and triggers.
- Run any [WardrikProtocol](https://hexdocs.pm/wardrik_protocol) operation from a form.

## Pages

| Page | What it shows |
| --- | --- |
| Chat | A chat with an agent: its answers as they stream in, and the calls that wait on you. Each new chat is a conversation of its own. |
| Agents | All agents and conversations you can access. |
| Agent | One agent's timeline, runs, running tool calls, triggers, definition, access and events. |
| Approvals | Tool calls that are waiting for approval. |
| Audit | The audit log. |
| Nodes | The nodes in the cluster and their resource use. |
| Operations | A form for each operation. |
| Settings | MCP servers, secrets, notify targets, OAuth apps and connections. Off until you turn them on. |
| Deployment | The health and the settings of a Wardrik daemon. Off until you turn them on. |

The pages update while agents run.

## Install

Add `wardrik_web` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:wardrik_web, "~> 0.1.0"}
  ]
end
```

## Add the dashboard to your router

You need:

* A Phoenix app with LiveView. An app created with `mix phx.new` works.
* A running Wardrik instance, for example `MyApp.AgentRuntime`.

Add the dashboard to your router:

```elixir
import WardrikWeb.Router

scope "/admin" do
  pipe_through [:browser, :require_admin]

  wardrik_dashboard "/wardrik",
    resolver: {MyAppWeb.WardrikResolver, []},
    on_mount: [{MyAppWeb.UserAuth, :require_admin}]
end
```

Open `/admin/wardrik` in your browser to see the dashboard.

Notes:

* Use a pipeline that fetches the session and checks CSRF tokens. Phoenix's `:browser` pipeline
  does both.
* Your `:on_mount` hooks run before the resolver. The resolver can read the assigns they set.
* The dashboard serves its own JavaScript and CSS. You don't need to change `app.js` or
  `app.css`.

## Write a resolver

The resolver decides who can use the dashboard. It returns the scope each person acts in.

```elixir
defmodule MyAppWeb.WardrikResolver do
  @behaviour WardrikWeb.Resolver

  @impl true
  def scope(%WardrikWeb.Resolver.Request{assigns: %{current_user: %{admin: true} = user}}, _opts),
    do: {:ok, MyApp.AgentRuntime.as(user.id)}

  def scope(_request, _opts), do: {:error, Wardrik.Error.new(:unauthorized, "Admins only.")}
end
```

The dashboard runs every action in this scope. Wardrik's authorizer checks each action.

The dashboard calls the resolver each time a page loads. When you remove someone's access, they
lose the dashboard the next time their browser reconnects.

The dashboard shows agents by ID, and the Audit page also shows people by ID. To show names, add
`names/3`. It returns a name for each ID it knows:

```elixir
@impl true
def names(_request, ids, _opts), do: MyApp.Directory.names(ids)
```

In the agent forms, people type a model's ID. To let them search for a model by name, add `models/2`.
It returns the name and ID of each model they can choose:

```elixir
@impl true
def models(_request, _opts),
  do: [{"Anthropic: Claude Haiku 4.5", "anthropic:claude-haiku-4-5"}]
```

## Show one of several Wardrik servers

The path can have parameters. Your `:on_mount` hook reads them, and the resolver returns a scope
for that server:

```elixir
scope "/projects/:project" do
  pipe_through [:browser, :require_user]

  wardrik_dashboard "/agents",
    resolver: {MyAppWeb.ProjectResolver, []},
    on_mount: [{MyAppWeb.UserAuth, :require_user}, MyAppWeb.ProjectHook],
    sidebar: {MyAppWeb.ProjectComponents, :sidebar},
    sidebar_pages: {MyAppWeb.ProjectComponents, :pages},
    sidebar_footer: {MyAppWeb.ProjectComponents, :account},
    pause_after: :timer.minutes(25)
end
```

* `:sidebar` is the function component at the top of the sidebar. It takes the place of the
  Wardrik wordmark. Use it to link back to the rest of your app.
* `:sidebar_pages` is the function component that lists the pages in the sidebar. It takes the place
  of the dashboard's own list. Use it to show one menu for your app's pages and the dashboard's.
* `:topbar` is the function component at the right end of the bar at the top of narrow screens, where
  the sidebar is a menu. Use it for what a person on a phone should see without opening the menu.
* `:sidebar_footer` is the function component at the bottom of the sidebar. It takes the place of the
  link to the documentation. Use it to show who is signed in.
* `:pause_after` is how long a page stays live when nobody uses it. After that time, the page
  sends no requests until the person clicks or returns to the browser window. Set it if the
  server sleeps when it's idle, because an open page would keep the server awake.

## Turn on the settings pages

Your app keeps its agents' MCP servers, secrets, notify targets and OAuth apps. The settings
pages list, add and remove them through a module you write. Each page you don't turn on shows
in the navigation, with a note on how to turn it on.

```elixir
wardrik_dashboard "/wardrik",
  resolver: {MyAppWeb.WardrikResolver, []},
  settings: [
    servers: {MyApp.WardrikServers, []},
    secrets: {MyApp.WardrikSecrets, []},
    connections: {MyApp.WardrikConnections, []}
  ]
```

`:servers`, `:secrets`, `:notify_targets`, `:oauth_apps`, `:computers` and `:prices` take a `WardrikWeb.Settings`.
`:connections` takes a `WardrikWeb.Connections`.

## Show a daemon's health and settings

If your dashboard shows a [Wardrik daemon](https://wardrik.tech), you can also turn on the Health and
Settings pages. Health runs the daemon's checks and asks for the secrets it needs. Settings changes
how many agents a node runs, timeouts and how agents call models.

```elixir
wardrik_dashboard "/wardrik",
  resolver: {MyAppWeb.WardrikResolver, []},
  deployment: {MyApp.WardrikDeployment, []}
```

Your module is a `WardrikWeb.Deployment`. It has one function, which runs an operation of the daemon,
for example over HTTP.

## Add pages, panels and tabs

Extensions add pages and panels to the dashboard, and tabs to an agent's page. See `WardrikWeb.Extension`. Write a page
with `use WardrikWeb.Page`.

```elixir
wardrik_dashboard "/wardrik",
  resolver: {MyAppWeb.WardrikResolver, []},
  extensions: [MyAppWeb.DashboardExtension]
```

## Draw an agent's UI

An agent shows a person cards, forms, buttons and charts with its tool `show`. The chat draws each
surface at the step that created it. A later step that changes the surface updates it there, and
what the person entered stays.

`WardrikWeb.Surface` draws an [A2UI](https://a2ui.org) 1.0 surface with the components of A2UI's
basic catalog, or of Wardrik's catalog, which adds `Chart` for values over time, `Table` for
records in columns and `KeyValue` for labeled values. Pass it the
surface's messages so far, and pass the whole list again as more arrive:

```elixir
<.live_component module={WardrikWeb.Surface} id="answer-surface" messages={@messages} />
```

When a person clicks a button whose action has an event, the page's process gets
`{WardrikWeb.Surface, message, data_model}`, with the A2UI `action` message, and the surface's data
model if the surface sets `sendDataModel`. The timeline sends both to the agent with `agent.ask`,
and the chat shows the button's `userMessage`.

## Guides

| To | Read |
| --- | --- |
| Add the dashboard to your router | `WardrikWeb.Router` |
| Decide who can open it | `WardrikWeb.Resolver`, [Who may do what](https://hexdocs.pm/wardrik/access.html) |
| Turn on more pages | `WardrikWeb.Policies`, `WardrikWeb.Workflows`, `WardrikWeb.Knowledge`, `WardrikWeb.Settings` |
| Add your own pages | `WardrikWeb.Extension`, `WardrikWeb.Page` |
| Draw an agent's UI in your own pages | `WardrikWeb.Surface` |

## Related

* [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.
* [WardrikProtocol](https://hexdocs.pm/wardrik_protocol) defines the operations that the dashboard runs.
* [WardrikA2UI](https://hexdocs.pm/wardrik_a2ui) checks and applies A2UI messages.
* The [Wardrik daemon](https://wardrik.tech) serves this dashboard at `/web`.

## License

Apache-2.0
