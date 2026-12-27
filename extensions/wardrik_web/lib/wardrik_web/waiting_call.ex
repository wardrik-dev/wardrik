defmodule WardrikWeb.WaitingCall do
  @moduledoc """
  A call that waits on a person, as `interrupts.list` returns it: what the agent wants to do, how
  long it has waited, who asked, and links to its run and its conversation. The person approves
  it, with a note if they like, or rejects it. A call that asks for a phrase runs only once the
  person types it.

  The Approvals page lists every agent's calls, and an agent's page lists its own. A page that
  shows the card passes its `"decide"` event to `decide/2`:

      def handle_event("decide", params, socket) do
        socket =
          socket
          |> WardrikWeb.WaitingCall.decide(params)
          |> load()

        {:noreply, socket}
      end
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [put_flash: 3]
  import WardrikWeb.Components

  @doc """
  Sends the person's decision to the agent, and says in the flash whether it got there. `params`
  are the card's: `"decision"` is `"approve"` or `"deny"`.
  """
  @spec decide(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def decide(socket, %{"decision" => decision} = params) do
    {operation, done} = name_operation(decision)

    input =
      params
      |> Map.take(["agent", "conversation", "interrupt", "note", "phrase"])
      |> Map.reject(fn {_key, value} -> value in [nil, ""] end)

    case Wardrik.Scope.run(socket.assigns.scope, operation, input) do
      {:ok, _answer} -> put_flash(socket, :info, done)
      {:error, error} -> put_flash(socket, :error, error.message)
    end
  end

  defp name_operation("approve"), do: {"agent.approve", "Approved."}
  defp name_operation("deny"), do: {"agent.deny", "Rejected."}

  @doc "A card for one waiting call. With `agent` set, the card names the agent and links to it."
  attr :waiting, :map, required: true
  attr :dashboard, :any, required: true
  attr :agent, :boolean, default: true
  attr :names, :map, default: %{}, doc: "Names of agents and people by ID."

  @spec card(map()) :: Phoenix.LiveView.Rendered.t()
  def card(assigns) do
    assigns =
      assign(assigns,
        id: assigns.waiting["agent"]["id"],
        conversation: assigns.waiting["conversation"],
        interrupt: assigns.waiting["interrupt"]
      )

    ~H"""
    <div class="card waiting-call">
      <header>
        <span>
          <.link :if={@agent} navigate={WardrikWeb.path(@dashboard, ["agents", @id])} title={@id}>{Map.get(
            @names,
            @id,
            @id
          )}</.link>
          <span :if={@conversation} class="sub" title={@conversation}>
            {if @agent, do: " · "}{@waiting["title"] || @conversation}
          </span>
          <span :if={!@agent and !@conversation} class="sub">Main conversation</span>
        </span>
        <span class="actions">
          <span :if={@waiting["since"]} class="sub">waiting {ago(@waiting["since"])}</span>
          <span class="pill waiting">waiting</span>
        </span>
      </header>
      <div class="body">
        <div style="font-weight: 600; margin-bottom: 4px">
          {@interrupt["message"] || "Approve #{@interrupt["name"]}?"}
        </div>
        <div class="sub">
          <code>{@interrupt["name"]}</code>
          <span :if={@waiting["asked"]}> · asked by {Map.get(
            @names,
            @waiting["asked"],
            @waiting["asked"]
          )}</span>
          <span :for={label <- @interrupt["labels"] || []} class="tag">{label}</span>
        </div>
        <div class="links">
          <.link
            :if={@waiting["run"]}
            navigate={
              WardrikWeb.path(@dashboard, ["agents", @id], %{
                "conversation" => @conversation,
                "tab" => "runs",
                "run" => @waiting["run"]
              })
            }
          >See its run</.link>
          <.link navigate={
            WardrikWeb.path(@dashboard, ["agents", @id], %{
              "conversation" => @conversation,
              "tab" => "timeline"
            })
          }>Open the conversation</.link>
        </div>
        <details :if={@interrupt["arguments"]} style="margin-top: 8px" open>
          <summary>Arguments</summary>
          <.json value={@interrupt["arguments"]} />
        </details>
        <form phx-submit="decide" class="filters" style="margin: 12px 0 0">
          <input type="hidden" name="decision" value="approve" />
          <input type="hidden" name="agent" value={@id} />
          <input type="hidden" name="conversation" value={@conversation} />
          <input type="hidden" name="interrupt" value={@interrupt["id"]} />
          <.phrase interrupt={@interrupt} />
          <input type="text" name="note" placeholder="Note (optional)" aria-label="Note" />
          <button class="btn primary">Approve</button>
          <button
            class="btn danger"
            type="button"
            phx-click="decide"
            phx-value-decision="deny"
            phx-value-agent={@id}
            phx-value-conversation={@conversation}
            phx-value-interrupt={@interrupt["id"]}
          >
            Reject
          </button>
        </form>
      </div>
    </div>
    """
  end
end
