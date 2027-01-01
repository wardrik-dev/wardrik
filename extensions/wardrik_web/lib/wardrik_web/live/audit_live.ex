defmodule WardrikWeb.AuditLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Pager

  @page 100

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> stream_configure(:events, dom_id: &event_dom_id/1)
       |> stream(:events, [])
       |> assign(page_title: "Audit", cursors: [], older: nil, error: nil, shown_names: %{})
       |> load()}

  @impl true
  def handle_event("page-" <> _turn = event, params, socket) do
    socket =
      socket
      |> update(:cursors, &Pager.turn(&1, event, params))
      |> load()

    {:noreply, socket}
  end

  defp load(socket) do
    newest = %{"limit" => @page, "order" => "newest"}
    input = put_before(newest, socket.assigns.cursors)

    case Wardrik.Scope.run(socket.assigns.scope, "audit.list", input) do
      {:ok, %{"events" => events} = page} ->
        ids = list_ids(events)
        names = socket.assigns.names.(ids)

        socket
        |> stream(:events, events, reset: true)
        |> assign(shown_names: names, error: nil)
        |> assign(:older, if(length(events) == @page, do: page["next"]))

      {:error, error} ->
        assign(socket, error: error.message)
    end
  end

  defp put_before(input, []), do: input
  defp put_before(input, [cursor | _newer]), do: Map.put(input, "ending_before", cursor)

  defp list_ids(events) do
    events
    |> Enum.flat_map(&[&1["data"]["agent"]["id"], &1["data"]["actor"]["id"]])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.head title="Audit" lead="Who changed what. The newest entries are at the top." />
    <div :if={@error} class="flash error">{@error}</div>
    <.event_stream
      timezone={@timezone}
      events={@streams.events}
      empty="No audit events yet."
      dashboard={@dashboard}
      agent
      names={@shown_names}
    />
    <Pager.pager list="events" older={@older} cursors={@cursors} />
    """
  end
end
