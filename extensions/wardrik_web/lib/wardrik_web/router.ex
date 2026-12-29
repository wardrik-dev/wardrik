defmodule WardrikWeb.Router do
  @moduledoc """
  Adds the dashboard to your Phoenix router. This is the first module to use: with this route and
  a `WardrikWeb.Resolver`, the dashboard works.

      import WardrikWeb.Router

      scope "/" do
        pipe_through :browser
        wardrik_dashboard "/wardrik", resolver: {MyAppWeb.WardrikResolver, []}
      end

    * The pipeline must fetch the session and check CSRF tokens. Phoenix's `:browser` pipeline
      does both.
    * The endpoint must serve the LiveView socket with the session:
      `socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]`.
    * The endpoint must have a `:pubsub_server`, which new Phoenix apps have. Uploading a file
      to an agent needs it.
  """

  @schema NimbleOptions.new!(
            resolver: [
              type: {:tuple, [:atom, :any]},
              required: true,
              doc: "A `{module, opts}` tuple for the `WardrikWeb.Resolver` to use."
            ],
            on_mount: [
              type: {:list, :any},
              default: [],
              doc:
                "Your `on_mount` hooks, for example the one that loads the signed-in user. They run before the resolver."
            ],
            extensions: [
              type: {:list, :atom},
              default: [],
              doc: "The `WardrikWeb.Extension` modules to add."
            ],
            settings: [
              type: :keyword_list,
              keys: Enum.map(WardrikWeb.SettingPage.keys(), &{&1, [type: :mod_arg]}),
              default: [],
              doc: """
              A `{module, opts}` tuple for each settings page to turn on. `:servers`, `:secrets`,
              `:notify_targets`, `:oauth_apps`, `:computers`, `:apis`, `:channels` and `:prices`
              take a `WardrikWeb.Settings`.
              `:connections` takes a `WardrikWeb.Connections`, `:knowledge` takes a
              `WardrikWeb.Knowledge`, `:policies` takes a `WardrikWeb.Policies`, and `:workflows` takes a
              `WardrikWeb.Workflows`.
              """
            ],
            deployment: [
              type: {:or, [:mod_arg, nil]},
              default: nil,
              doc: """
              A `{module, opts}` tuple for a `WardrikWeb.Deployment`, which turns on the Health and
              Settings pages for a daemon.
              """
            ],
            title: [
              type: :string,
              default: "Dashboard",
              doc: """
              The dashboard's name. The browser's tab shows it for a page that sets no title of its
              own, and the sidebar shows it at the top unless `:sidebar` is set.
              """
            ],
            suggestions: [
              type: {:or, [:mod_arg, nil]},
              default: nil,
              doc: """
              A `{module, opts}` tuple for a `WardrikWeb.Suggestions`, which returns the owners
              whose suggestions the Approvals page shows. Without it, the page shows the person's
              own.
              """
            ],
            socket_path: [
              type: :string,
              default: "/live",
              doc: "The path of the endpoint's LiveView socket."
            ],
            sign_in: [
              type: :string,
              default: "/",
              doc: "The path to redirect to when the resolver refuses access."
            ],
            sidebar: [
              type: {:or, [{:tuple, [:atom, :atom]}, nil]},
              default: nil,
              doc: """
              A `{module, function}` pair for the function component to show at the top of the
              sidebar in place of the dashboard's `:title`. It gets the page's assigns.
              """
            ],
            sidebar_pages: [
              type: {:or, [{:tuple, [:atom, :atom]}, nil]},
              default: nil,
              doc: """
              A `{module, function}` pair for the function component that lists the pages in the
              sidebar in place of the dashboard's own list. It gets the page's assigns, with the
              page's path in `@here`. `@chats` is always empty, because the chat page lists the
              chats itself.
              """
            ],
            topbar: [
              type: {:or, [{:tuple, [:atom, :atom]}, nil]},
              default: nil,
              doc: """
              A `{module, function}` pair for the function component to show at the right end of
              the bar at the top of narrow screens, where the sidebar is a menu. It gets the page's
              assigns. Use it for what a person on a phone should see without opening the menu,
              such as notifications.
              """
            ],
            sidebar_footer: [
              type: {:or, [{:tuple, [:atom, :atom]}, nil]},
              default: nil,
              doc: """
              A `{module, function}` pair for the function component to show at the bottom of the
              sidebar in place of the link to the documentation. It gets the page's assigns.
              """
            ],
            assistant: [
              type: {:or, [{:tuple, [:atom, :atom]}, nil]},
              default: nil,
              doc: """
              A `{module, function}` pair for the function that finds the agent that a person
              chats with beside the settings pages. The function takes the page's `Wardrik.Scope`
              and returns the agent's ID, or `nil` when the person has no assistant. Each message
              in the chat describes the page to the agent. When a page's `WardrikWeb.Settings`
              implements `c:WardrikWeb.Settings.save_tool/1`, the page's form fills in from the
              agent's call of that tool. The chat is off while this option is `nil`.
              """
            ],
            owner_names: [
              type: {:or, [{:tuple, [:atom, :atom]}, nil]},
              default: nil,
              doc: """
              A `{module, function}` pair for the function that names the orgs on pages that list
              items by owner. The function takes the page's `Wardrik.Scope` and returns a map from
              each org's ID to its name, such as `%{"default" => "Acme"}`. Without it, each org
              shows its ID.
              """
            ],
            pause_after: [
              type: {:or, [:pos_integer, nil]},
              default: nil,
              doc: """
              How long a page that nobody uses stays live, in milliseconds. The page then sends no
              requests until the person clicks or returns to the browser window. Set it if your
              daemon sleeps when it's idle, because an open page would keep it awake.
              """
            ],
            live_session: [
              type: :atom,
              default: :wardrik_web,
              doc:
                "The name of the live session. Set a different name for each dashboard if you mount more than one."
            ]
          )

  @doc """
  Mounts the dashboard at `path`.

  The path, and the scopes around it, can have parameters such as `:project`. The dashboard's links
  keep the values from the page's URL, and your `:on_mount` hooks get them as params.

  ## Options

  #{NimbleOptions.docs(@schema)}
  """
  defmacro wardrik_dashboard(path, opts) do
    quote bind_quoted: [path: path, opts: opts] do
      {session_name, hooks, dashboard} =
        __MODULE__
        |> Phoenix.Router.scoped_path(path)
        |> WardrikWeb.Router.__dashboard__(opts)

      scope path, alias: false, as: false do
        get "/assets/:asset", WardrikWeb.Assets, :show

        live_session session_name,
          on_mount: hooks ++ [{WardrikWeb.Mount, dashboard}],
          root_layout: {WardrikWeb.Layouts, :root},
          layout: {WardrikWeb.Layouts, :app} do
          live "/", WardrikWeb.AgentsLive
          live "/new", WardrikWeb.NewAgentLive
          live "/chat", WardrikWeb.ChatLive
          live "/chat/:agent", WardrikWeb.ChatLive
          live "/agents/:agent", WardrikWeb.AgentLive
          live "/approvals", WardrikWeb.ApprovalsLive
          live "/audit", WardrikWeb.AuditLive
          live "/nodes", WardrikWeb.NodesLive
          live "/operations", WardrikWeb.OperationsLive
          live "/operations/:operation", WardrikWeb.OperationLive

          for page <- WardrikWeb.SettingPage.all(),
              do: live("/#{page.path}", page.live, page.key)

          if dashboard.deployment do
            live "/health", WardrikWeb.HealthLive
            live "/settings", WardrikWeb.DeploymentLive
          end

          for page <- WardrikWeb.Dashboard.pages(dashboard),
              do: live("/x/#{page.path}", page.live)
        end
      end
    end
  end

  @doc false
  @spec __dashboard__(String.t(), keyword()) :: {atom(), [term()], WardrikWeb.Dashboard.t()}
  def __dashboard__(prefix, opts) do
    opts = NimbleOptions.validate!(opts, @schema)
    {name, opts} = Keyword.pop!(opts, :live_session)
    {hooks, opts} = Keyword.pop!(opts, :on_mount)
    opts = Keyword.update!(opts, :settings, &build_settings/1)
    {name, hooks, struct!(WardrikWeb.Dashboard, [prefix: prefix] ++ opts)}
  end

  defp build_settings(settings) do
    settings
    |> Map.new()
    |> Map.replace_lazy(:workflows, &WardrikWeb.WorkflowsAdapter.wrap/1)
  end
end
