defmodule WardrikWeb.AgentsLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Follow

  @statuses ~w(running parked idle asleep unreadable)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(
        page_title: "Agents",
        query: "",
        only: "",
        agents: [],
        agent_names: %{},
        error: nil
      )
      |> assign(shown: [], statuses: @statuses)
      |> load()
      |> Follow.agents()

    {:ok, socket}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     socket
     |> assign(query: params["query"] || "", only: params["only"] || "")
     |> filter()}
  end

  @impl true
  def handle_info({Follow, _message} = message, socket),
    do: {:noreply, Follow.handle(message, socket, &load/1)}

  defp load(socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "agents.list", %{}) do
      {:ok, %{"agents" => agents}} ->
        ids =
          agents
          |> Enum.map(& &1["id"])
          |> Enum.uniq()

        names = socket.assigns.names.(ids)

        socket
        |> assign(agents: agents, agent_names: names, error: nil)
        |> filter()

      {:error, error} ->
        assign(socket, error: error.message)
    end
  end

  defp filter(%{assigns: %{agents: agents, only: only} = assigns} = socket) do
    query = String.downcase(assigns.query)

    shown =
      Enum.filter(
        agents,
        &((only == "" or &1["status"] == only) and matches?(&1, assigns.agent_names, query))
      )

    assign(socket, :shown, shown)
  end

  defp matches?(agent, names, query) do
    "#{names[agent["id"]]} #{label(agent)}"
    |> String.downcase()
    |> String.contains?(query)
  end

  defp label(%{"id" => id, "conversation" => conversation}), do: "#{id} · #{conversation}"
  defp label(%{"id" => id}), do: id

  defp count(agents, status), do: Enum.count(agents, &(&1["status"] == status))

  defp link_to(dashboard, agent),
    do:
      WardrikWeb.path(dashboard, ["agents", agent["id"]], %{
        "conversation" => agent["conversation"]
      })

  @impl true
  def render(assigns) do
    ~H"""
    <.head title="Agents" lead="All agents and conversations you can access.">
      <:actions>
        <.live live={@live} stopped={@stopped} />
        <.link class="btn primary" navigate={WardrikWeb.path(@dashboard, ["new"])}>New agent</.link>
      </:actions>
    </.head>

    <div :if={@error} class="flash error">{@error}</div>

    <div class="stats">
      <div class="stat"><b>{length(@agents)}</b><span>agents and conversations</span></div>
      <div :for={status <- @statuses} class="stat">
        <b>{count(@agents, status)}</b><span>{status}</span>
      </div>
    </div>

    <.panels dashboard={@dashboard} slot={:agents} scope={@scope} assigns={%{agents: @agents}} />

    <form id="agents-filter" class="filters" phx-change="filter" phx-submit="filter">
      <input
        type="search"
        name="query"
        value={@query}
        placeholder="Find an agent"
        aria-label="Find an agent"
        phx-debounce="150"
      />
      <select name="only" aria-label="Status">
        <option value="">Any status</option>
        <option :for={status <- @statuses} value={status} selected={status == @only}>{status}</option>
      </select>
    </form>

    <div class="card">
      <table class="list stack">
        <thead>
          <tr>
            <th>Agent</th>
            <th>Status</th>
            <th class="num">Queued</th>
            <th class="num">Spent today</th>
            <th class="wide">Next run</th>
            <th class="wide">Node</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={agent <- @shown} :key={label(agent)}>
            <td class="lead">
              <.link navigate={link_to(@dashboard, agent)} title={agent["id"]}>{Map.get(
                @agent_names,
                agent["id"],
                agent["id"]
              )}</.link>
              <div :if={agent["conversation"]} class="sub">{agent["conversation"]}</div>
            </td>
            <td data-label="Status"><.status value={agent["status"]} /></td>
            <td class="num" data-label="Queued">{agent["pending"]}</td>
            <td class="num" data-label="Spent today">{usd(agent["spent_today"]["usd"])}</td>
            <td class="wide sub" data-label="Next run">{ago(agent["next_run"])}</td>
            <td class="wide sub mono" data-label="Node">{agent["node"] || "—"}</td>
          </tr>
        </tbody>
      </table>
      <div :if={@shown == []} class="empty">
        {if @agents == [], do: "No agents yet.", else: "No agent matches."}
      </div>
    </div>
    """
  end
end
