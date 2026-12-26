defmodule WardrikWeb.Layouts do
  @moduledoc false
  use Phoenix.Component

  alias Phoenix.LiveView.JS
  alias WardrikWeb.Dashboard

  @recent 10

  @doc """
  The HTML document: assets, CSRF token and socket path.

  `data-1p-ignore` on the body turns the 1Password extension off on the page. The extension scans
  every element the page adds or removes, which slows a chat while an answer streams in.
  """
  @spec root(map()) :: Phoenix.LiveView.Rendered.t()
  def root(assigns) do
    {js, css} = WardrikWeb.Assets.names()
    assigns = assign(assigns, js: js, css: css)

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <meta name="wardrik-socket" content={@dashboard.socket_path} />
        <title>{assigns[:page_title] || @dashboard.title}</title>
        <link rel="stylesheet" href={WardrikWeb.path(@dashboard, ["assets", @css])} />
        <script defer src={WardrikWeb.path(@dashboard, ["assets", @js])}>
        </script>
      </head>
      <body data-1p-ignore>
        {@inner_content}
      </body>
    </html>
    """
  end

  @doc "The layout of each dashboard page: navigation and flash messages."
  @spec app(map()) :: Phoenix.LiveView.Rendered.t()
  def app(assigns) do
    ~H"""
    <.shell
      dashboard={@dashboard}
      here={@here}
      flash={@flash}
      content={@inner_content}
      page={assigns}
    />
    """
  end

  @doc """
  The layout of the chat page: the navigation, with the person's recent conversations and the
  agents to chat with under "Chat".

  It reads these assigns from the page:

    * `@recent` - the person's conversations across agents, the one with the latest message
      first. Each is a map with `"agent"`, `"id"` and `"title"`.
    * `@search` - the text that the recent conversations are searched for.
    * `@chats` - the agents to chat with, each with an `id` and a `name`.
    * `@agent` and `@conversation` - the open chat.
    * `@waiting` - the calls that are waiting for a person.

  The recent conversations and the agents are folded until the person opens them, and a list stays
  open in the browser tab. Each agent and conversation shows how many calls are waiting in it. The first #{@recent}
  recent conversations are listed, and the others are folded under them.
  """
  @spec chat(map()) :: Phoenix.LiveView.Rendered.t()
  def chat(assigns) do
    ~H"""
    <.shell dashboard={@dashboard} here={@here} flash={@flash} content={@inner_content} page={assigns}>
      <:chats>
        <button class="nav sub start" type="button" phx-click="new" phx-value-agent={@agent}>
          New chat
        </button>
        <.fold id="chat-recent" label="Recent">
          <form id="chat-search" class="search" phx-change="search" phx-submit="search">
            <input
              type="search"
              name="search"
              value={@search}
              placeholder="Find a chat"
              aria-label="Find a chat"
              phx-debounce="200"
            />
          </form>
          <div :if={@recent == []} class="none">
            {if @search == "", do: "No chats yet.", else: "No chat matches."}
          </div>
          <.recent
            :if={@recent != []}
            dashboard={@dashboard}
            recent={@recent}
            names={@agent_names}
            agent={@agent}
            open={@conversation}
            waiting={@waiting}
          />
        </.fold>
        <.fold id="chat-agents" label="Agents">
          <div :for={chat <- @chats} class={["agent", chat.id == @agent && "open"]}>
            <.link
              class={["nav", "sub", chat.id == @agent && !@conversation && "on"]}
              navigate={WardrikWeb.path(@dashboard, ["chat", chat.id])}
              aria-current={chat.id == @agent && !@conversation && "page"}
              title={chat.id}
            >
              <span class="name">{chat.name}</span>
              <.waiting count={waits(@waiting, chat.id, nil)} />
            </.link>
            <button
              class="new"
              type="button"
              phx-click="new"
              phx-value-agent={chat.id}
              title={"New chat with #{chat.name}"}
              aria-label={"New chat with #{chat.name}"}
            >
              +
            </button>
          </div>
        </.fold>
      </:chats>
    </.shell>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fold(assigns) do
    ~H"""
    <details class="fold" id={@id} phx-hook="Fold" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>{@label}</summary>
      {render_slot(@inner_block)}
    </details>
    """
  end

  attr :dashboard, Dashboard, required: true
  attr :recent, :list, required: true
  attr :names, :map, required: true
  attr :agent, :string, required: true
  attr :open, :string, required: true
  attr :waiting, :list, required: true

  defp recent(assigns) do
    {shown, older} = Enum.split(assigns.recent, @recent)
    assigns = assign(assigns, shown: shown, older: older)

    ~H"""
    <.conversation
      :for={conversation <- @shown}
      dashboard={@dashboard}
      conversation={conversation}
      names={@names}
      on={conversation["agent"] == @agent and conversation["id"] == @open}
      waiting={@waiting}
    />
    <details
      :if={@older != []}
      class="older"
      open={Enum.any?(@older, &(&1["agent"] == @agent and &1["id"] == @open))}
    >
      <summary phx-click={%JS{}}>{length(@older)} older</summary>
      <.conversation
        :for={conversation <- @older}
        dashboard={@dashboard}
        conversation={conversation}
        names={@names}
        on={conversation["agent"] == @agent and conversation["id"] == @open}
        waiting={@waiting}
      />
    </details>
    """
  end

  attr :dashboard, Dashboard, required: true
  attr :conversation, :map, required: true
  attr :names, :map, required: true
  attr :on, :boolean, required: true
  attr :waiting, :list, required: true

  defp conversation(assigns) do
    %{"agent" => agent, "id" => id} = assigns.conversation
    assigns = assign(assigns, agent: agent, id: id, name: Map.get(assigns.names, agent, agent))

    ~H"""
    <.link
      class={["nav", "thread", @on && "on"]}
      navigate={WardrikWeb.path(@dashboard, ["chat", @agent], %{"conversation" => @id})}
      aria-current={@on && "page"}
      title={"#{@conversation["title"]}, with #{@name}"}
    >
      <span class="name">{@conversation["title"]}</span>
      <.waiting count={waits(@waiting, @agent, @id)} />
    </.link>
    """
  end

  attr :count, :integer, required: true

  defp waiting(assigns) do
    ~H"""
    <span :if={@count > 0} class="count" title="Waiting for your approval">{@count}</span>
    """
  end

  defp waits(waiting, agent, conversation),
    do: Enum.count(waiting, &(&1["agent"]["id"] == agent and &1["conversation"] == conversation))

  attr :dashboard, Dashboard, required: true
  attr :here, :string, required: true
  attr :flash, :map, required: true
  attr :content, :any, required: true
  attr :page, :map, required: true
  slot :chats

  defp shell(assigns) do
    ~H"""
    <div
      class="shell"
      id="wardrik-shell"
      phx-window-keydown={close_menu()}
      phx-key="Escape"
      phx-window-focus={@page.paused && WardrikWeb.Pause.resume_event()}
    >
      <header class="topbar">
        <button
          class="menu"
          type="button"
          aria-label="Menu"
          aria-controls="wardrik-nav"
          aria-expanded="false"
          phx-click={open_menu()}
        >
          <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">
            <path
              d="M4 7h16M4 12h16M4 17h16"
              stroke="currentColor"
              stroke-width="1.75"
              stroke-linecap="round"
            />
          </svg>
        </button>
        <.wordmark dashboard={@dashboard} />
        <div :if={@dashboard.topbar} class="topbar-end"><.topbar shell={assigns} /></div>
      </header>
      <div class="scrim" phx-click={close_menu()} aria-hidden="true"></div>
      <nav class="side" id="wardrik-nav" aria-label="Dashboard">
        <.top shell={assigns} />
        <div class="pages">
          <.list shell={assigns} />
        </div>
        <div class="foot"><.foot shell={assigns} /></div>
      </nav>
      <main class="main">
        <div
          :if={@page.paused}
          class="flash paused"
          role="status"
          phx-click={WardrikWeb.Pause.resume_event()}
        >
          Updates are paused because nobody has used this page for a while.
          <button class="btn" type="button">Resume</button>
        </div>
        <div
          :if={msg = Phoenix.Flash.get(@flash, :info)}
          class="flash info"
          role="status"
          phx-click="lv:clear-flash"
          phx-value-key="info"
          title="Dismiss"
        >
          {msg}<span class="close" aria-hidden="true">×</span>
        </div>
        <div
          :if={msg = Phoenix.Flash.get(@flash, :error)}
          class="flash error"
          role="alert"
          phx-click="lv:clear-flash"
          phx-value-key="error"
          title="Dismiss"
        >
          {msg}<span class="close" aria-hidden="true">×</span>
        </div>
        {@content}
      </main>
    </div>
    """
  end

  attr :shell, :map, required: true

  defp top(%{shell: %{dashboard: %{sidebar: {module, function}}} = shell}),
    do: apply(module, function, [shell.page])

  defp top(assigns) do
    ~H"""
    <.wordmark dashboard={@shell.dashboard} />
    """
  end

  attr :shell, :map, required: true

  defp topbar(%{shell: %{dashboard: %{topbar: {module, function}}} = shell}),
    do: apply(module, function, [shell.page])

  attr :shell, :map, required: true

  defp foot(%{shell: %{dashboard: %{sidebar_footer: {module, function}}} = shell}),
    do: apply(module, function, [shell.page])

  defp foot(assigns) do
    ~H"""
    <a href="https://wardrik.tech" target="_blank" rel="noopener">Documentation ↗</a>
    """
  end

  attr :shell, :map, required: true

  defp list(%{shell: %{dashboard: %{sidebar_pages: {module, function}}} = shell}) do
    page = assign(shell.page, :chats, shell.chats)
    apply(module, function, [page])
  end

  defp list(assigns) do
    ~H"""
    <.pages dashboard={@shell.dashboard} here={@shell.here} chats={@shell.chats} />
    """
  end

  attr :dashboard, Dashboard, required: true
  attr :here, :string, required: true
  attr :chats, :list, required: true

  defp pages(assigns) do
    ~H"""
    <.nav dashboard={@dashboard} here={@here} to={["chat"]} label="Chat" exact />
    <div :if={@chats != []} class="chats">{render_slot(@chats)}</div>
    <.nav dashboard={@dashboard} here={@here} to={[]} label="Agents" also={["agents"]} />
    <.nav dashboard={@dashboard} here={@here} to={["approvals"]} label="Approvals" />
    <.settings dashboard={@dashboard} here={@here} group="Work" />
    <.fold id="menu-for-agents" label="For agents">
      <.settings dashboard={@dashboard} here={@here} group="For agents" />
    </.fold>
    <.fold id="menu-for-developers" label="For developers">
      <.settings dashboard={@dashboard} here={@here} group="For developers" />
    </.fold>
    <.fold id="menu-rules-and-keys" label="Rules and keys">
      <.settings dashboard={@dashboard} here={@here} group="Rules and keys" />
    </.fold>
    <.fold id="menu-deployment" label="Deployment">
      <.nav
        :if={@dashboard.deployment}
        dashboard={@dashboard}
        here={@here}
        to={["settings"]}
        label="Settings"
      />
      <.nav
        :if={@dashboard.deployment}
        dashboard={@dashboard}
        here={@here}
        to={["health"]}
        label="Health"
      />
      <.nav dashboard={@dashboard} here={@here} to={["audit"]} label="Audit" />
    </.fold>
    <.fold id="menu-advanced" label="Advanced">
      <.settings dashboard={@dashboard} here={@here} group="Advanced" />
      <.nav dashboard={@dashboard} here={@here} to={["nodes"]} label="Nodes" />
      <.nav dashboard={@dashboard} here={@here} to={["operations"]} label="Operations" />
    </.fold>
    <div :if={Dashboard.pages(@dashboard) != []} class="group">More</div>
    <.nav
      :for={page <- Dashboard.pages(@dashboard)}
      dashboard={@dashboard}
      here={@here}
      to={["x", page.path]}
      label={page.label}
    />
    """
  end

  attr :dashboard, Dashboard, required: true
  attr :here, :string, required: true
  attr :group, :string, required: true

  defp settings(assigns) do
    ~H"""
    <.nav
      :for={page <- WardrikWeb.SettingPage.list_group(@group)}
      dashboard={@dashboard}
      here={@here}
      to={[page.path]}
      label={page.label}
      off={!Map.has_key?(@dashboard.settings, page.key)}
    />
    """
  end

  attr :dashboard, Dashboard, required: true

  defp wordmark(assigns) do
    ~H"""
    <.link class="wordmark" navigate={WardrikWeb.path(@dashboard, [])}>
      <span>{@dashboard.title}<span class="dot">.</span></span><small :if={is_nil(@dashboard.sidebar)}>operators</small>
    </.link>
    """
  end

  # The menu slides in only on narrow screens. On wide screens the attribute has no effect.
  defp open_menu do
    %JS{}
    |> JS.set_attribute({"data-menu", "open"}, to: "#wardrik-shell")
    |> JS.set_attribute({"aria-expanded", "true"}, to: "#wardrik-shell .menu")
    |> JS.focus_first(to: "#wardrik-nav")
  end

  defp close_menu do
    %JS{}
    |> JS.remove_attribute("data-menu", to: "#wardrik-shell")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#wardrik-shell .menu")
  end

  attr :dashboard, Dashboard, required: true
  attr :here, :string, required: true
  attr :to, :list, required: true
  attr :label, :string, required: true
  attr :also, :list, default: []
  attr :off, :boolean, default: false

  attr :exact, :boolean,
    default: false,
    doc: "marks the link only on its own page, not on pages under it"

  defp nav(assigns) do
    path = WardrikWeb.path(assigns.dashboard, assigns.to)
    also = Enum.map(assigns.also, &WardrikWeb.path(assigns.dashboard, [&1]))

    on =
      assigns.here == path or
        (assigns.to != [] and not assigns.exact and String.starts_with?(assigns.here, path <> "/")) or
        Enum.any?(also, &String.starts_with?(assigns.here, &1 <> "/"))

    assigns = assign(assigns, path: path, on: on)

    ~H"""
    <.link class={["nav", @on && "on", @off && "off"]} navigate={@path} aria-current={@on && "page"}>
      {@label}<span :if={@off} class="tag">off</span>
    </.link>
    """
  end
end
