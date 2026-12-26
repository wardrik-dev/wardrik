defmodule WardrikWeb.SuggestionCard do
  @moduledoc """
  A suggestion that waits on a person, as `suggestions.list` returns it: the idea, why it would
  help, who suggested it, and the steps that accepting it runs. The person accepts it, or declines
  it with a note.

  The Approvals page lists the open suggestions of each owner that `WardrikWeb.Suggestions` gives.
  A page that shows the card passes its `"suggestion"` event to `decide/2`.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [put_flash: 3]
  import WardrikWeb.Components

  @doc """
  Lists the open suggestions of the owners in the dashboard's `:suggestions`, or of the person
  without it. An owner whose suggestions the person may not list is skipped.
  """
  @spec list(Phoenix.LiveView.Socket.t()) :: [map()]
  def list(%{assigns: %{scope: scope, dashboard: dashboard}}) do
    for owner <- list_owners(dashboard.suggestions, scope),
        {:ok, %{"suggestions" => suggestions}} <- [list_open(scope, owner)],
        suggestion <- suggestions,
        do: suggestion
  end

  defp list_owners(nil, _scope), do: ["me"]
  defp list_owners({module, opts}, scope), do: module.owners(scope, opts)

  defp list_open(scope, owner),
    do: Wardrik.Scope.run(scope, "suggestions.list", %{"owner" => owner, "status" => "open"})

  @doc """
  Accepts or declines the suggestion, and says in the flash how it went. `params` are the card's:
  `"decision"` is `"accept"` or `"decline"`.
  """
  @spec decide(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def decide(socket, %{"decision" => decision} = params) do
    input =
      params
      |> Map.take(["owner", "name", "note"])
      |> Map.reject(fn {_key, value} -> value in [nil, ""] end)

    socket.assigns.scope
    |> Wardrik.Scope.run("suggestions.#{decision}", input)
    |> say(socket)
  end

  defp say({:ok, %{"status" => "accepted"}}, socket),
    do: put_flash(socket, :info, "Accepted. Its steps ran.")

  defp say({:ok, %{"status" => "declined"}}, socket), do: put_flash(socket, :info, "Declined.")
  defp say({:ok, %{"note" => note}}, socket), do: put_flash(socket, :error, note)
  defp say({:error, error}, socket), do: put_flash(socket, :error, error.message)

  @doc "A card for one open suggestion."
  attr :suggestion, :map, required: true
  attr :names, :map, default: %{}, doc: "Names of agents and people by ID."

  @spec card(map()) :: Phoenix.LiveView.Rendered.t()
  def card(assigns) do
    ~H"""
    <div class="card suggestion">
      <header>
        <span>
          {@suggestion["title"]}
          <span class="sub"> · for {Map.get(@names, @suggestion["owner"], @suggestion["owner"])}</span>
        </span>
        <span class="actions">
          <span class="sub">suggested {ago(@suggestion["made_at"])}</span>
          <span class="pill">suggestion</span>
        </span>
      </header>
      <div class="body">
        <div style="margin-bottom: 4px">{@suggestion["reason"]}</div>
        <div class="sub" title={@suggestion["made_by"]}>
          Suggested by {Map.get(@names, @suggestion["made_by"], @suggestion["made_by"])}
        </div>
        <details style="margin-top: 8px">
          <summary>Accepting it runs {length(@suggestion["steps"])} step(s)</summary>
          <div :for={step <- @suggestion["steps"]} style="margin-top: 6px">
            <code>{step["operation"]}</code>
            <.json value={step["input"]} />
          </div>
        </details>
        <form phx-submit="suggestion" class="filters" style="margin: 12px 0 0">
          <input type="hidden" name="decision" value="decline" />
          <input type="hidden" name="owner" value={@suggestion["owner"]} />
          <input type="hidden" name="name" value={@suggestion["name"]} />
          <button
            class="btn primary"
            type="button"
            phx-click="suggestion"
            phx-value-decision="accept"
            phx-value-owner={@suggestion["owner"]}
            phx-value-name={@suggestion["name"]}
          >
            Accept
          </button>
          <input type="text" name="note" placeholder="Why not? (optional)" aria-label="Note" />
          <button class="btn">Decline</button>
        </form>
      </div>
    </div>
    """
  end
end
