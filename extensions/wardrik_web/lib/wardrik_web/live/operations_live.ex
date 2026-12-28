defmodule WardrikWeb.OperationsLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components
  import WardrikWeb.SectionCard

  alias WardrikWeb.Operations

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Operations", query: "")}

  @impl true
  def handle_event("filter", %{"query" => query}, socket),
    do: {:noreply, assign(socket, :query, query)}

  defp groups(operations) do
    operations
    |> Enum.sort_by(& &1.id)
    |> Enum.group_by(& &1.subject)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp matching(query) do
    query =
      query
      |> String.trim()
      |> String.downcase()

    Enum.filter(WardrikProtocol.operations(), fn operation ->
      query == "" or
        String.contains?(String.downcase(operation.id <> " " <> operation.summary), query)
    end)
  end

  @impl true
  def render(assigns) do
    {inbound, people} =
      assigns.query
      |> matching()
      |> Enum.split_with(&Operations.inbound?/1)

    assigns = assign(assigns, people: groups(people), inbound: groups(inbound))

    ~H"""
    <.head
      title="Operations"
      lead="Run any operation from a form. Operations you can't access return an error."
    />

    <form id="operations-filter" class="filters" phx-change="filter" phx-submit="filter">
      <input
        type="search"
        name="query"
        value={@query}
        placeholder="Find an operation"
        aria-label="Find an operation"
        phx-debounce="100"
      />
    </form>

    <.section_card :if={@people != []} id="operations">
      <.group
        :for={{subject, operations} <- @people}
        id={"operations-" <> subject}
        subject={subject}
        operations={operations}
        dashboard={@dashboard}
        open
      />
    </.section_card>
    <div :if={@people == [] and @inbound == []} class="card empty">No operation matches.</div>

    <.section_card
      :if={@inbound != []}
      id="inbound-operations"
      title="Called by webhooks and chat apps"
    >
      <:facts>Running one here sends a request as if it came from that service.</:facts>
      <.group
        :for={{subject, operations} <- @inbound}
        id={name_inbound(@query) <> subject}
        subject={subject}
        operations={operations}
        dashboard={@dashboard}
        open={@query != ""}
      />
    </.section_card>
    """
  end

  defp name_inbound(""), do: "inbound-"
  defp name_inbound(_query), do: "found-inbound-"

  attr :id, :string, required: true
  attr :subject, :string, required: true
  attr :operations, :list, required: true
  attr :dashboard, :any, required: true
  attr :open, :boolean, required: true

  defp group(assigns) do
    ~H"""
    <.section id={@id} label={@subject} count={length(@operations)} open={@open}>
      <.section_table id={@id <> "-rows"} rows={@operations} even>
        <:col :let={operation} label="Operation">
          <.link
            class="section-name"
            navigate={WardrikWeb.path(@dashboard, ["operations", operation.id])}
          >
            <code>{operation.id}</code>
          </.link>
        </:col>
        <:col :let={operation} label="What it does">{operation.summary}</:col>
        <:col :let={operation} label="Effect" numeric>
          <span class={["tag", operation.effect]}>{operation.effect}</span>
        </:col>
      </.section_table>
    </.section>
    """
  end
end
