defmodule WardrikWeb.AuditLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  @page 100

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> stream_configure(:events, dom_id: &event_dom_id/1)
       |> stream(:events, [])
       |> assign(page_title: "Audit", next: nil, done: false, error: nil, shown_names: %{})
       |> more()}

  @impl true
  def handle_event("more", _params, socket), do: {:noreply, more(socket)}

  defp more(socket) do
    newest = %{"limit" => @page, "order" => "newest"}
    input = continue(newest, socket.assigns.next)

    case Wardrik.Scope.run(socket.assigns.scope, "audit.list", input) do
      {:ok, %{"events" => events} = page} ->
        ids = list_ids(events)
        names = socket.assigns.names.(ids)

        socket
        |> stream(:events, events)
        |> assign(shown_names: names)
        |> assign(next: page["next"], done: length(events) < @page)

      {:error, error} ->
        assign(socket, error: error.message)
    end
  end

  defp continue(input, nil), do: input
  defp continue(input, next), do: Map.put(input, "ending_before", next)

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
    <div :if={!@done} class="pager">
      <button class="btn" phx-click="more">Show older</button>
    </div>
    """
  end
end
