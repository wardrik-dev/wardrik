defmodule WardrikWeb.Dashboard do
  @moduledoc """
  The settings of one mounted dashboard.

  `WardrikWeb.Router.wardrik_dashboard/2` creates it. Every page gets it as `@dashboard`.

  ## Fields

    * `:prefix` - the path the dashboard is mounted at.
    * `:resolver` - `{module, opts}`, the `WardrikWeb.Resolver` that returns each person's scope.
    * `:extensions` - the `WardrikWeb.Extension` modules that add pages and panels.
    * `:settings` - a `{module, opts}` tuple for each settings page that is on, by page.
    * `:deployment` - `{module, opts}`, the `WardrikWeb.Deployment` of the Health and Settings
      pages, or `nil` while they're off.
    * `:title` - the dashboard's name, which the browser's tab and the top of the sidebar show.
    * `:suggestions` - `{module, opts}`, the `WardrikWeb.Suggestions` that lists the owners whose
      suggestions the Approvals page shows, or `nil` for the person's own.
    * `:socket_path` - the path of the endpoint's LiveView socket.
    * `:sign_in` - where to redirect people the resolver refuses.
    * `:sidebar` - `{module, function}`, the function component at the top of the sidebar, or `nil`.
    * `:sidebar_pages` - `{module, function}`, the function component that lists the pages in the
      sidebar, or `nil`.
    * `:topbar` - `{module, function}`, the function component at the right end of the bar at the top of
      narrow screens, or `nil`.
    * `:sidebar_footer` - `{module, function}`, the function component at the bottom of the sidebar, or
      `nil`.
    * `:assistant` - the `{module, function}` that returns the ID of the agent a person chats with
      beside the settings pages, or `nil`.
    * `:owner_names` - the `{module, function}` that returns each org's name, or `nil`.
    * `:pause_after` - how long, in milliseconds, a page that nobody uses stays live, or `nil`.
  """

  @enforce_keys [:prefix, :resolver]
  defstruct [
    :prefix,
    :resolver,
    extensions: [],
    settings: %{},
    deployment: nil,
    title: "Dashboard",
    suggestions: nil,
    socket_path: "/live",
    sign_in: "/",
    sidebar: nil,
    sidebar_pages: nil,
    topbar: nil,
    sidebar_footer: nil,
    assistant: nil,
    owner_names: nil,
    pause_after: nil
  ]

  @type t() :: %__MODULE__{
          prefix: String.t(),
          resolver: {module(), term()},
          extensions: [module()],
          settings: %{optional(atom()) => {module(), term()}},
          deployment: {module(), term()} | nil,
          title: String.t(),
          suggestions: {module(), term()} | nil,
          socket_path: String.t(),
          sign_in: String.t(),
          sidebar: {module(), atom()} | nil,
          sidebar_pages: {module(), atom()} | nil,
          topbar: {module(), atom()} | nil,
          sidebar_footer: {module(), atom()} | nil,
          assistant: {module(), atom()} | nil,
          owner_names: {module(), atom()} | nil,
          pause_after: pos_integer() | nil
        }

  @doc "Returns the pages that the extensions add."
  @spec pages(t()) :: [WardrikWeb.Page.t()]
  def pages(%__MODULE__{extensions: extensions}), do: Enum.flat_map(extensions, & &1.pages())

  @doc "Returns the panels (LiveComponents) that the extensions add to `slot`."
  @spec panels(t(), WardrikWeb.Extension.slot()) :: [module()]
  def panels(%__MODULE__{extensions: extensions}, slot),
    do: Enum.flat_map(extensions, & &1.panels(slot))

  @doc "Returns the tabs that the extensions add to `slot`, for the page with `assigns`."
  @spec tabs(t(), WardrikWeb.Extension.tab_slot(), map()) :: [WardrikWeb.Extension.tab()]
  def tabs(%__MODULE__{extensions: extensions}, slot, assigns),
    do: Enum.flat_map(extensions, & &1.tabs(slot, assigns))
end
