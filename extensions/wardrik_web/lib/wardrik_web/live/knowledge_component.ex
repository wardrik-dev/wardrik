defmodule WardrikWeb.KnowledgeComponent do
  @moduledoc false
  use Phoenix.LiveComponent

  import WardrikWeb.SectionCard

  @conventions "AGENTS.md"

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket,
         loaded: false,
         instructions: nil,
         context: [],
         owners: [],
         query: "",
         hits: nil,
         conventions: @conventions
       )}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, if(socket.assigns.loaded, do: socket, else: load(socket))}
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket) do
    case String.trim(query) do
      "" -> {:noreply, assign(socket, query: "", hits: nil)}
      query -> {:noreply, assign(socket, query: query, hits: search(socket.assigns, query))}
    end
  end

  defp load(socket) do
    %{scope: scope, agent: agent} = socket.assigns
    definition = read_definition(scope, agent)

    assign(socket,
      loaded: true,
      instructions: definition["instructions"],
      context: list_context(definition["context"]),
      owners:
        scope
        |> list_owners(agent)
        |> Enum.map(&list_files(scope, &1))
    )
  end

  defp read_definition(scope, agent) do
    case Wardrik.Scope.run(scope, "agent.definition", %{"agent" => agent}) do
      {:ok, %{"definition" => definition}} -> definition
      {:error, _error} -> %{}
    end
  end

  defp list_context(%{"files" => files}), do: files
  defp list_context(files) when is_list(files), do: files
  defp list_context(_none), do: []

  defp list_owners(scope, agent) do
    with %{} <- WardrikProtocol.operation("agent.resolved"),
         {:ok, resolved} <- Wardrik.Scope.run(scope, "agent.resolved", %{"agent" => agent}) do
      resolved["knowledge"] || []
    else
      _none -> []
    end
  end

  defp list_files(scope, owner) do
    case Wardrik.Scope.run(scope, "knowledge.list", %{"owner" => owner}) do
      {:ok, %{"files" => files}} -> %{owner: owner, files: files, error: nil}
      {:error, error} -> %{owner: owner, files: [], error: error.message}
    end
  end

  defp search(%{scope: scope, agent: agent, owners: owners}, query) do
    memory = {"Its memory", nil, "agent.memory_search", %{"agent" => agent}}

    shared =
      for %{owner: owner} <- owners,
          do: {"#{owner}'s knowledge", owner, "knowledge.search", %{"owner" => owner}}

    for {title, owner, operation, input} <- [memory | shared] do
      case Wardrik.Scope.run(scope, operation, Map.put(input, "query", query)) do
        {:ok, %{"hits" => hits}} -> %{title: title, owner: owner, hits: hits, error: nil}
        {:error, error} -> %{title: title, owner: owner, hits: [], error: error.message}
      end
    end
  end

  defp conventions?(files), do: Enum.any?(files, &(&1["path"] == @conventions))

  defp link_hit(%{owner: nil}, path, file_path, _knowledge_path), do: file_path.(path)

  defp link_hit(%{owner: owner}, path, _file_path, knowledge_path),
    do: knowledge_path.(owner, path)

  attr :to, :any, required: true
  slot :inner_block, required: true

  defp maybe_link(%{to: to} = assigns) when is_binary(to) do
    ~H"""
    <.link class="section-name" navigate={@to}>{render_slot(@inner_block)}</.link>
    """
  end

  defp maybe_link(assigns) do
    ~H"""
    {render_slot(@inner_block)}
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="knowledge-tab">
      <div class="card">
        <header>Read before every run</header>
        <div class="body">
          <details :if={@instructions} class="instructions">
            <summary>Its instructions</summary>
            <div class="text">{@instructions}</div>
          </details>
          <p :if={!@instructions} class="sub">It has no instructions.</p>
          <p :if={@context != []} class="sub">The files it adds to each turn:</p>
          <ul :if={@context != []}>
            <li :for={path <- @context}>
              <.maybe_link to={@file_path.(path)}><code>{path}</code></.maybe_link>
            </li>
          </ul>
          <p :if={Enum.any?(@owners, &conventions?(&1.files))} class="sub">
            The conventions of the shared knowledge it reads:
          </p>
          <ul>
            <li :for={%{owner: owner, files: files} <- @owners} :if={conventions?(files)}>
              <.maybe_link to={@knowledge_path.(owner, @conventions)}>
                <code>{@conventions}</code>
              </.maybe_link>
              <span class="sub"> of {owner}</span>
            </li>
          </ul>
        </div>
      </div>

      <.section_card id="shared-knowledge" title="Shared knowledge it can search">
        <.section_empty :if={@owners == []}>It reads no shared knowledge.</.section_empty>
        <.section
          :for={%{owner: owner, files: files, error: error} <- @owners}
          id={"shared-knowledge-" <> owner}
          label={owner}
          count={length(files)}
          open
        >
          <.section_empty :if={error}>{error}</.section_empty>
          <.section_table :if={files != []} id={"shared-files-" <> owner} rows={files}>
            <:col :let={file} label="File">
              <.maybe_link to={@knowledge_path.(owner, file["path"])}>
                <code>{file["path"]}</code>
              </.maybe_link>
            </:col>
          </.section_table>
          <:more :if={@knowledge_path.(owner, nil)} navigate={@knowledge_path.(owner, nil)}>
            Open this knowledge
          </:more>
        </.section>
      </.section_card>

      <div class="card">
        <header>Search what it knows</header>
        <div class="body">
          <form phx-submit="search" phx-target={@myself} class="filters">
            <input
              type="search"
              name="query"
              value={@query}
              placeholder="Search its memory and shared knowledge"
              aria-label="Search"
            />
            <button class="btn">Search</button>
          </form>
        </div>
      </div>

      <.section_card :if={@hits} id="knowledge-hits" title="What matches">
        <.section
          :for={{group, index} <- Enum.with_index(@hits)}
          id={"knowledge-hits-#{index}"}
          label={group.title}
          count={length(group.hits)}
          open
        >
          <.section_empty :if={group.error}>{group.error}</.section_empty>
          <.section_empty :if={!group.error and group.hits == []}>Nothing matches.</.section_empty>
          <.section_table :if={group.hits != []} id={"hits-#{index}"} rows={group.hits} even>
            <:col :let={hit} label="File">
              <.maybe_link to={link_hit(group, hit["path"], @file_path, @knowledge_path)}>
                <code>{hit["path"]}</code>
              </.maybe_link>
            </:col>
            <:col :let={hit} label="Excerpt">
              <span class="section-excerpt">{hit["excerpt"]}</span>
            </:col>
          </.section_table>
        </.section>
      </.section_card>
    </div>
    """
  end
end
