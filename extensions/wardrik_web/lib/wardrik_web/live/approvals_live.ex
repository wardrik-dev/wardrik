defmodule WardrikWeb.ApprovalsLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Follow
  alias WardrikWeb.SuggestionCard
  alias WardrikWeb.WaitingCall

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(page_title: "Approvals", interrupts: [], suggestions: [], error: nil)
      |> assign(:shown_names, %{})
      |> load()
      |> Follow.agents()

    {:ok, socket}
  end

  @impl true
  def handle_event("decide", params, socket) do
    socket =
      socket
      |> WaitingCall.decide(params)
      |> load()

    {:noreply, socket}
  end

  def handle_event("suggestion", params, socket) do
    socket =
      socket
      |> SuggestionCard.decide(params)
      |> load()

    {:noreply, socket}
  end

  @impl true
  def handle_info({Follow, _message} = message, socket),
    do: {:noreply, Follow.handle(message, socket, &load/1)}

  defp load(socket) do
    socket
    |> assign(:suggestions, SuggestionCard.list(socket))
    |> load_interrupts()
    |> put_names()
  end

  defp put_names(%{assigns: assigns} = socket) do
    waiting = Enum.flat_map(assigns.interrupts, &[&1["agent"]["id"], &1["asked"]])
    suggested = Enum.flat_map(assigns.suggestions, &[&1["made_by"], &1["owner"]])

    names =
      (waiting ++ suggested)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> assigns.names.()

    assign(socket, :shown_names, names)
  end

  defp load_interrupts(socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "interrupts.list", %{}) do
      {:ok, %{"interrupts" => interrupts}} -> assign(socket, interrupts: interrupts, error: nil)
      {:error, error} -> assign(socket, error: error.message)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.head title="Approvals" lead="Tool calls waiting for approval, and suggestions from agents.">
      <:actions><.live live={@live} stopped={@stopped} /></:actions>
    </.head>
    <div :if={@error} class="flash error">{@error}</div>
    <div :if={@interrupts == []} class="card empty">No pending approvals.</div>
    <WaitingCall.card
      :for={waiting <- @interrupts}
      :key={{waiting["agent"]["id"], waiting["conversation"], waiting["interrupt"]["id"]}}
      waiting={waiting}
      dashboard={@dashboard}
      names={@shown_names}
    />
    <h2 :if={@suggestions != []}>Suggestions</h2>
    <SuggestionCard.card
      :for={suggestion <- @suggestions}
      :key={{suggestion["owner"], suggestion["name"]}}
      suggestion={suggestion}
      names={@shown_names}
    />
    """
  end
end
