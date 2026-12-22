defmodule WardrikWeb.Surface do
  @moduledoc """
  Draws an A2UI surface from the messages that describe it, with the components of A2UI's basic
  catalog. `WardrikA2UI` checks and applies the messages.

      <.live_component module={WardrikWeb.Surface} id="item-1-surface" messages={messages} />

    * `:messages` - the A2UI messages so far, oldest first. The component shows the surface that
      the first `createSurface` creates.

  The component keeps the surface between renders and applies only the messages that are new, so
  that a page can pass the whole list again each time it renders, for example from a stream item.
  It keeps what a person enters in the surface's data model, and which tab and dialog are open, so
  that nothing resets when the page renders again. Until a component arrives, a placeholder holds
  its place.

  A refused message changes nothing, and the component says that part of the answer can't be shown.

  When a person clicks a button whose action has an event, the component sends the page's process
  `{WardrikWeb.Surface, message, data_model}`, where `message` is the A2UI `action` message, and
  `data_model` is the surface's data model if the surface sets `sendDataModel`, or `nil`.
  """

  use Phoenix.LiveComponent

  alias WardrikA2UI.Action
  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Surfaces

  @impl true
  def mount(socket) do
    surfaces = Surfaces.new([Catalog.wardrik(), Catalog.basic()])

    {:ok,
     assign(socket,
       surfaces: surfaces,
       applied: 0,
       shown: nil,
       problem: nil,
       open: %{},
       filters: %{},
       touched: MapSet.new()
     )}
  end

  @impl true
  def update(%{id: id, messages: messages}, socket) do
    socket = assign(socket, :id, id)

    {:ok,
     messages
     |> Enum.drop(socket.assigns.applied)
     |> Enum.reduce(socket, &apply_message/2)}
  end

  defp apply_message(message, socket) do
    socket = update(socket, :applied, &(&1 + 1))

    case Surfaces.apply(socket.assigns.surfaces, message) do
      {:ok, surfaces} ->
        socket
        |> assign(:surfaces, surfaces)
        |> choose_shown(message)

      {:error, _error} ->
        assign(socket, :problem, "Part of this answer can't be shown.")
    end
  end

  defp choose_shown(%{assigns: %{shown: nil}} = socket, %{"createSurface" => %{"surfaceId" => id}}),
       do: assign(socket, :shown, id)

  defp choose_shown(socket, _message), do: socket

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :surface, fetch_shown(assigns))

    ~H"""
    <div class="surface" id={@id}>
      <form
        :if={@surface}
        id={"#{@id}-form"}
        phx-change="change"
        phx-submit="submit"
        phx-target={@myself}
      >
        <WardrikWeb.Catalog.component
          id="root"
          scope={Scope.root(@surface)}
          ui={
            %WardrikWeb.Catalog.UI{
              prefix: @id,
              target: @myself,
              open: @open,
              filters: @filters,
              touched: @touched
            }
          }
        />
      </form>
      <p :if={@problem} class="sub">{@problem}</p>
    </div>
    """
  end

  defp fetch_shown(%{shown: nil}), do: nil

  defp fetch_shown(%{surfaces: surfaces, shown: id}) do
    case Surfaces.fetch(surfaces, id) do
      {:ok, surface} -> surface
      :error -> nil
    end
  end

  @impl true
  def handle_event("change", %{"_target" => ["filter", place], "filter" => filters}, socket),
    do: {:noreply, update(socket, :filters, &Map.put(&1, place, Map.fetch!(filters, place)))}

  def handle_event("change", %{"_target" => [group, path | _rest]} = params, socket) do
    value =
      params
      |> Map.fetch!(group)
      |> Map.fetch!(path)
      |> convert(group)

    {:noreply,
     socket
     |> put_data(path, value)
     |> update(:touched, &MapSet.put(&1, path))}
  end

  def handle_event("change", _params, socket), do: {:noreply, socket}

  def handle_event("submit", _params, socket), do: {:noreply, socket}

  def handle_event("open", %{"place" => place, "index" => index}, socket) do
    position = String.to_integer(index)
    {:noreply, update(socket, :open, &Map.put(&1, place, position))}
  end

  def handle_event("act", %{"component" => id, "path" => path, "indexes" => indexes}, socket) do
    surface = fetch_shown(socket.assigns)
    {:ok, component} = Surface.fetch_component(surface, id)
    scope = %{Scope.root(surface) | path: path, indexes: read_indexes(indexes)}

    case Action.build(scope, component) do
      {:ok, message} ->
        send(self(), {__MODULE__, message, share_data(surface)})
        {:noreply, socket}

      {:error, error} ->
        {:noreply, assign(socket, :problem, error.message)}
    end
  end

  defp convert(value, "flag"), do: value == "true"
  defp convert(value, "number"), do: Conversion.to_number(value)
  defp convert(values, "choice"), do: Enum.reject(values, &(&1 == ""))
  defp convert(value, "text"), do: value

  defp put_data(socket, path, value) do
    surface =
      socket.assigns
      |> fetch_shown()
      |> Surface.put_data(path, value)

    update(socket, :surfaces, &Surfaces.put(&1, surface))
  end

  defp share_data(%Surface{send_data_model: true, data: data}), do: data
  defp share_data(_surface), do: nil

  defp read_indexes(""), do: []

  defp read_indexes(indexes) do
    indexes
    |> String.split(",")
    |> Enum.map(&String.to_integer/1)
  end
end
