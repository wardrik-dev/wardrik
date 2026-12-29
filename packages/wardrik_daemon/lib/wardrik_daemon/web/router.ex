defmodule WardrikDaemon.Web.Router do
  @moduledoc false
  use Phoenix.Router

  import Phoenix.LiveView.Router
  import WardrikWeb.Router

  # The dashboard is the release's own operator page, and keeps the release's name.
  # credo:disable-for-next-line Wardrik.Credo.Check.NoProductNameInText
  @title "Wardrik"

  pipeline :browser do
    plug :fetch_query_params
    plug :fetch_session
    plug :fetch_live_flash
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  scope "/web" do
    pipe_through(:browser)

    get("/sign-in", WardrikDaemon.Web.SignIn, :show)
    get("/sign-out", WardrikDaemon.Web.SignIn, :out)

    wardrik_dashboard("/",
      title: @title,
      resolver: {WardrikDaemon.Web.Resolver, []},
      extensions: [WardrikDaemon.Web.Pages],
      deployment: {WardrikDaemon.Web.Deployment, []},
      assistant: {WardrikDaemon.Web.Assistant, :find},
      suggestions: {WardrikDaemon.Web.SuggestionOwners, []},
      settings: [
        knowledge: {WardrikDaemon.Web.KnowledgeOwners, []},
        policies: {WardrikDaemon.Web.PolicyOwners, []},
        workflows: {WardrikDaemon.Web.WorkflowOwners, []},
        servers:
          {WardrikDaemon.Web.Settings,
           kind: "servers",
           columns: [{"URL", "url"}, {"Authentication", "auth"}],
           common: ~w(name url auth tools)},
        secrets: {WardrikDaemon.Web.SecretSettings, []},
        notify_targets:
          {WardrikDaemon.Web.Settings,
           kind: "notify_targets",
           columns: [
             {"URL", "url"},
             {"Channel", "channel"},
             {"Room", "room"},
             {"Signing secret", "secret"}
           ],
           common: ~w(name url secret channel room)},
        oauth_apps:
          {WardrikDaemon.Web.Settings,
           kind: "oauth_apps",
           columns: [
             {"Issuer", "issuer"},
             {"Client ID", "client_id"},
             {"Sign-in", "flow"},
             {"Scopes", "scopes"}
           ],
           common: ~w(name issuer client_id client_secret scopes)},
        computers:
          {WardrikDaemon.Web.Settings,
           kind: "computers",
           columns: [{"Image", "image"}, {"CPUs", "cpus"}, {"Memory (GB)", "memory_gb"}],
           common: ~w(name image setup network secrets)},
        apis:
          {WardrikDaemon.Web.Settings,
           kind: "apis",
           columns: [{"Description", "openapi"}, {"Base URL", "base_url"}],
           common: ~w(name openapi discovery base_url auth schemes only)},
        channels:
          {WardrikDaemon.Web.Settings,
           kind: "channels",
           columns: [{"Type", "type"}],
           common: ~w(name type token signing_secret app_token domains members direct)},
        prices: {WardrikDaemon.Web.PriceSettings, []},
        connections: {WardrikDaemon.Web.ConnectionSettings, []}
      ],
      socket_path: "/web/live",
      sign_in: "/web/sign-in"
    )
  end
end
