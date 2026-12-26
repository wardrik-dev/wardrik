defmodule WardrikWeb.Test.Resolver do
  @moduledoc false
  @behaviour WardrikWeb.Resolver

  @impl true
  def scope(%WardrikWeb.Resolver.Request{session: %{"user" => user}}, server),
    do: {:ok, Wardrik.Scope.new(server, wardrik: :test, principal: user)}

  def scope(_request, _server), do: {:error, Wardrik.Error.new(:unauthorized, "Sign in first.")}

  @impl true
  def names(_request, ids, _server),
    do: Map.take(%{"triage" => "Triage desk", "acme/@ana" => "Ana Silva"}, ids)

  @impl true
  def models(_request, _server),
    do: [
      {"Z.AI: GLM-5", "zai:glm-5"},
      {"Anthropic: Claude Haiku 4.5", "anthropic:claude-haiku-4-5"}
    ]

  @impl true
  def timezone(_request, _server), do: "America/Los_Angeles"
end

defmodule WardrikWeb.Test.Extension do
  @moduledoc false
  use WardrikWeb.Extension

  @impl WardrikWeb.Extension
  def pages,
    do: [%WardrikWeb.Page{path: "extra", label: "Extra", live: WardrikWeb.Test.ExtraLive}]

  @impl WardrikWeb.Extension
  def panels(:agents), do: [WardrikWeb.Test.Panel]
  def panels(:secrets), do: [WardrikWeb.Test.OwnerPanel]
  def panels(_slot), do: []

  @impl WardrikWeb.Extension
  def tabs(:agent, %{agent: agent}), do: [{"Overview", "/overview/#{agent}"}]
end

defmodule WardrikWeb.Test.ExtraLive do
  @moduledoc false
  use Phoenix.LiveView

  def render(assigns), do: ~H"<p>Extra page for {@scope.principal.id}</p>"
end

defmodule WardrikWeb.Test.Panel do
  @moduledoc false
  use Phoenix.LiveComponent

  def render(assigns), do: ~H"<p>Panel sees {length(@agents)} agents</p>"
end

defmodule WardrikWeb.Test.OwnerPanel do
  @moduledoc false
  use Phoenix.LiveComponent

  def render(assigns), do: ~H"<p>Panel for {@owner}'s secrets</p>"
end

defmodule WardrikWeb.Test.Sidebar do
  @moduledoc false
  use Phoenix.Component

  def top(assigns), do: ~H"<b>Project of {@scope.principal.id}</b>"

  def pages(assigns) do
    ~H"""
    <b class="here">{@here}</b>
    <div :if={@chats != []} class="own-chats">{render_slot(@chats)}</div>
    """
  end

  def bell(assigns) do
    ~H"""
    <button class="bell">Notifications for {@here}</button>
    """
  end

  def account(assigns), do: ~H"<b>Signed in as {@scope.principal.id}</b>"
end

defmodule WardrikWeb.Test.Router do
  @moduledoc false
  use Phoenix.Router
  import Phoenix.LiveView.Router
  import WardrikWeb.Router

  pipeline :browser do
    plug :fetch_query_params
    plug :fetch_session
    plug :fetch_live_flash
    plug :protect_from_forgery
  end

  scope "/" do
    pipe_through :browser

    wardrik_dashboard("/ops",
      resolver: {WardrikWeb.Test.Resolver, WardrikWeb.Test.Server},
      extensions: [WardrikWeb.Test.Extension],
      settings: [
        knowledge: {WardrikWeb.Test.KnowledgeOwners, []},
        policies: {WardrikWeb.Test.PolicyOwners, []},
        workflows: {WardrikWeb.Test.WorkflowOwners, []},
        servers: {WardrikWeb.Test.Servers, []},
        secrets: {WardrikWeb.Test.Secrets, []},
        connections: {WardrikWeb.Test.Connections, []},
        prices: {WardrikWeb.Test.Prices, []}
      ],
      deployment: {WardrikWeb.Test.Deployment, []},
      assistant: {WardrikWeb.Test.Assistant, :find},
      sign_in: "/sign-in"
    )

    wardrik_dashboard("/daemon",
      resolver: {WardrikWeb.Test.Resolver, WardrikWeb.Test.Server},
      live_session: :daemon,
      deployment: {WardrikWeb.Test.Daemon, ["acme", "acme/@ana"]}
    )

    wardrik_dashboard("/projects/:project/ops",
      resolver: {WardrikWeb.Test.Resolver, WardrikWeb.Test.Server},
      live_session: :project,
      sidebar: {WardrikWeb.Test.Sidebar, :top},
      sidebar_pages: {WardrikWeb.Test.Sidebar, :pages},
      topbar: {WardrikWeb.Test.Sidebar, :bell},
      sidebar_footer: {WardrikWeb.Test.Sidebar, :account},
      pause_after: :timer.minutes(10)
    )
  end
end

defmodule WardrikWeb.Test.Endpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :wardrik_web

  @session [store: :cookie, key: "_test", signing_salt: "test-salt"]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session]]

  plug Plug.Session, @session
  plug WardrikWeb.Test.Router
end

defmodule WardrikWeb.Test.Assistant do
  @moduledoc "Finds the assistant that the dashboard's settings pages chat with, for tests."

  def find(_scope), do: "assistant"
end
