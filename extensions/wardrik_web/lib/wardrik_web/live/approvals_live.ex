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
    />
    <h2 :if={@suggestions != []}>Suggestions</h2>
    <SuggestionCard.card
      :for={suggestion <- @suggestions}
      :key={{suggestion["owner"], suggestion["name"]}}
      suggestion={suggestion}
    />
    """
  end
end
