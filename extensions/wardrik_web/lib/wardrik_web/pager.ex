defmodule WardrikWeb.Pager do
  @moduledoc """
  The buttons "Show newer" and "Show older" under a list that shows one page at a time, the newest
  page first. An agent's page and the Audit page use them.

  The LiveView keeps `@cursors`, the cursor of each page that the reader opened, the last one first.
  An empty list is the newest page. The LiveView reads the page that starts at the first cursor.

      def handle_event("page-" <> _turn = event, params, socket) do
        socket =
          socket
          |> update(:cursors, &WardrikWeb.Pager.turn(&1, event, params))
          |> load()

        {:noreply, socket}
      end

      <WardrikWeb.Pager.pager list="events" older={@older} cursors={@cursors} />
  """

  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc """
  Returns the cursors after the reader clicks a button. `event` is `"page-older"`, with the cursor of
  the page to open in `params`, or `"page-newer"`.
  """
  @spec turn([term()], String.t(), map()) :: [term()]
  def turn(cursors, "page-older", %{"cursor" => cursor}), do: [cursor | cursors]
  def turn(cursors, "page-newer", _params), do: Enum.drop(cursors, 1)

  attr :list, :string,
    required: true,
    doc: "The DOM ID of the list. A click moves the focus to it."

  attr :older, :any, required: true, doc: "The cursor of the next page back, or `nil`."
  attr :cursors, :list, required: true, doc: "The cursors of the pages that the reader opened."

  @doc "The buttons. A button shows only when there is a page to open."
  @spec pager(map()) :: Phoenix.LiveView.Rendered.t()
  def pager(assigns) do
    ~H"""
    <div :if={@cursors != [] or @older} class="pager">
      <button :if={@cursors != []} class="btn" phx-click={push_turn("page-newer", %{}, @list)}>
        Show newer
      </button>
      <button
        :if={@older}
        class="btn"
        phx-click={push_turn("page-older", %{"cursor" => @older}, @list)}
      >
        Show older
      </button>
    </div>
    """
  end

  defp push_turn(event, value, list) do
    event
    |> JS.push(value: value)
    |> JS.focus_first(to: "##{list}")
  end
end
