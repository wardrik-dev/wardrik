defmodule WardrikWeb.Extension do
  @moduledoc """
  Adds your own pages, panels and tabs to the dashboard, such as a page that shows what each team
  spends.

  A page is a LiveView with its own link in the navigation. A panel is a LiveComponent shown on
  an existing page. A tab is a link that an existing page shows before its own tabs.

  List your extensions in `WardrikWeb.Router.wardrik_dashboard/2`:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        extensions: [MyAppWeb.DashboardExtension]

  An extension looks like this:

      defmodule MyAppWeb.DashboardExtension do
        use WardrikWeb.Extension

        @impl WardrikWeb.Extension
        def pages, do: [%WardrikWeb.Page{path: "fleet", label: "Fleet", live: MyApp.FleetLive}]

        @impl WardrikWeb.Extension
        def panels(:agents), do: [MyApp.BulkActions]
        def panels(_slot), do: []

        @impl WardrikWeb.Extension
        def tabs(:agent, %{agent: agent}), do: [{"Cost", "/costs/\#{agent}"}]
      end

  Every panel gets `@scope` and `@dashboard`. Each slot also passes these assigns:

  | Slot | Where the panel is shown | Assigns |
  | --- | --- | --- |
  | `:agents` | Above the agents list | `@agents`: the result of `agents.list` |
  | `:agent` | Next to an agent's timeline | `@agent`: the agent ID. `@conversation`: the conversation ID. `@read`: the result of `agent.read` |
  | `:policy` | Below the policy editor | `@policy`: the policy's entry in `policies.list`, or `nil` for a new one. `@name`: the name it would be saved as. `@edited`: the edited rules, or `nil` while the YAML doesn't read |
  | `:servers`, `:secrets`, `:notify_targets`, `:oauth_apps`, `:computers`, `:apis`, `:channels`, `:prices` | Below the form on that settings page | `@owner`: whose settings the page shows |
  """

  @typedoc "The page that shows a tab. `:agent` is an agent's page."
  @type tab_slot() :: :agent

  @typedoc "A tab's label, and the path that it links to."
  @type tab() :: {String.t(), String.t()}

  @typedoc "Where a panel is shown."
  @type slot() ::
          :agents
          | :agent
          | :policy
          | :servers
          | :secrets
          | :notify_targets
          | :oauth_apps
          | :computers
          | :apis
          | :channels
          | :prices

  @doc "Returns the pages the extension adds. Defaults to `[]`."
  @callback pages() :: [WardrikWeb.Page.t()]

  @doc "Returns the panels the extension adds to `slot`. Defaults to `[]`."
  @callback panels(slot()) :: [module()]

  @doc """
  Returns the tabs the extension adds before the page's own. Defaults to `[]`.

  It gets the page's assigns. For `:agent`, `@agent` is the agent ID, and `@conversation` is the
  conversation ID, or `nil` when the page shows all the agent's conversations.
  """
  @callback tabs(tab_slot(), assigns :: map()) :: [tab()]

  defmacro __using__(_opts) do
    quote do
      @behaviour WardrikWeb.Extension

      @impl WardrikWeb.Extension
      def pages, do: []

      @impl WardrikWeb.Extension
      def panels(_slot), do: []

      @impl WardrikWeb.Extension
      def tabs(_slot, _assigns), do: []

      defoverridable pages: 0, panels: 1, tabs: 2
    end
  end
end
