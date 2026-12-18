defmodule WardrikWeb.KnowledgeLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Owners
  alias WardrikWeb.SettingPage

  @impl true
  def mount(_params, _session, socket) do
    page = SettingPage.fetch!(:knowledge)
    source = socket.assigns.dashboard.settings[:knowledge]

    socket =
      assign(socket,
        page: page,
        page_title: page.label,
        source: source,
        owners: list_owners(source, socket.assigns.scope),
        owner: nil,
        counts: %{},
        file: nil
      )

    {:ok, socket}
  end

  defp list_owners(nil, _scope), do: []
  defp list_owners({module, opts}, scope), do: module.owners(scope, opts)

  @impl true
  def handle_params(params, _uri, socket) do
    %{owners: owners, scope: scope} = socket.assigns
    owner = params["owner"] || List.first(owners)
    counts = Owners.count(owners, &list_files(scope, &1))
    {:noreply, assign(socket, owner: owner, file: params["file"], counts: counts)}
  end

  defp list_files(scope, owner) do
    with {:ok, %{"files" => files}} <-
           Wardrik.Scope.run(scope, "knowledge.list", %{"owner" => owner}),
         do: {:ok, files}
  end

  @impl true
  def handle_event("owner", %{"owner" => owner}, socket) do
    %{dashboard: dashboard, page: page} = socket.assigns

    {:noreply,
     push_patch(socket, to: WardrikWeb.path(dashboard, [page.path], %{"owner" => owner}))}
  end

  defp link_files(dashboard, page, owner) do
    fn
      nil -> WardrikWeb.path(dashboard, [page.path], %{"owner" => owner})
      file -> WardrikWeb.path(dashboard, [page.path], %{"owner" => owner, "file" => file})
    end
  end

  defp source_files(owner) do
    %{
      of: %{"owner" => owner},
      list: "knowledge.list",
      read: "knowledge.read",
      search: "knowledge.search",
      put: "knowledge.put",
      delete: "knowledge.delete",
      about:
        "Pick a file to read it. To set the conventions every agent follows, create AGENTS.md."
    }
  end

  @impl true
  def render(%{source: nil} = assigns) do
    ~H"""
    <.head title={@page.label} lead={@page.lead} />
    <.off key={@page.key} behaviour={@page.behaviour} />
    """
  end

  def render(assigns) do
    ~H"""
    <.head title={@page.label} lead={@page.lead} />
    <.owner_picker owners={@owners} owner={@owner} counts={@counts} person={@scope.principal.id} />
    <.live_component
      module={WardrikWeb.FilesComponent}
      id={"knowledge-" <> @owner}
      scope={@scope}
      source={source_files(@owner)}
      path={@file}
      link={link_files(@dashboard, @page, @owner)}
    />
    """
  end
end
