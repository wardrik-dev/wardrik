defmodule WardrikWeb.KnowledgeLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Owners
  alias WardrikWeb.PageChat
  alias WardrikWeb.SettingPage

  @impl true
  def mount(_params, _session, socket) do
    page = SettingPage.fetch!(:knowledge)
    source = socket.assigns.dashboard.settings[:knowledge]

    socket =
      socket
      |> assign(
        page: page,
        page_title: page.label,
        source: source,
        owners: list_owners(source, socket.assigns.scope),
        names: Owners.read_names(socket.assigns.dashboard, socket.assigns.scope),
        owner: nil,
        sections: [],
        problems: [],
        file: nil
      )
      |> PageChat.attach(&describe_chat/1)

    {:ok, socket}
  end

  defp list_owners(nil, _scope), do: []
  defp list_owners({module, opts}, scope), do: module.owners(scope, opts)

  @impl true
  def handle_params(params, _uri, socket) do
    %{owners: owners, scope: scope, names: names} = socket.assigns
    person = scope.principal.id
    owner = params["owner"] || Owners.choose_owner(owners, person)

    {sections, problems} =
      Owners.group(owners, &list_files(scope, &1), person: person, names: names)

    socket
    |> assign(owner: owner, file: params["file"], sections: sections, problems: problems)
    |> then(&{:noreply, &1})
  end

  defp list_files(scope, owner) do
    with {:ok, %{"files" => files}} <-
           Wardrik.Scope.run(scope, "knowledge.list", %{"owner" => owner}),
         do: {:ok, files}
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

  defp describe_chat(socket) do
    %{page: page, owner: owner, file: file} = socket.assigns

    [PageChat.describe_page(page), describe_owner(owner), describe_file(file)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp describe_owner(nil), do: nil

  defp describe_owner(owner),
    do: "The page lists every owner's knowledge. The person has the #{owner} owner's files open."

  defp describe_file(nil), do: nil
  defp describe_file(file), do: "The person has the file #{file} open."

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
    <.problems problems={@problems} />
    <section
      :for={section <- @sections}
      id={"knowledge-section-" <> Owners.name_id(section)}
      class={["owner-section", section.owner == @owner && "open"]}
    >
      <.link
        :if={section.owner != @owner}
        class="owner-toggle"
        patch={link_files(@dashboard, @page, section.owner).(nil)}
      >
        <.owner_heading section={section} />
      </.link>
      <.owner_heading :if={section.owner == @owner} section={section} />
      <.live_component
        :if={section.owner == @owner}
        module={WardrikWeb.FilesComponent}
        id={"knowledge-" <> @owner}
        scope={@scope}
        source={source_files(@owner)}
        path={@file}
        link={link_files(@dashboard, @page, @owner)}
      />
    </section>

    <PageChat.toggle chat={@chat} open={@chat_open} />
    <PageChat.drawer
      timezone={@timezone}
      chat={@chat}
      open={@chat_open}
      items={@streams.items}
      more={@more}
      shown={@shown}
      working={@chat_working}
      links={PageChat.list_links(@dashboard, @input)}
      prompts={Map.get(@page.prompts, :any, [])}
    />
    """
  end
end
