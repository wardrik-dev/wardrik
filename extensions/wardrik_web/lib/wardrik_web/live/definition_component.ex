defmodule WardrikWeb.DefinitionComponent do
  @moduledoc false
  use Phoenix.LiveComponent

  import WardrikWeb.Components

  alias WardrikWeb.Form
  alias WardrikWeb.NewAgent

  @schema WardrikProtocol.operation("agent.define").input
  @common ~w(model instructions tools display_name description)
  # Triggers have their own tab. The page sets the agent.
  @elsewhere ~w(agent triggers)

  @spec common() :: [String.t()]
  def common, do: @common

  @spec schema() :: map()
  def schema, do: @schema

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket,
         params: nil,
         current: nil,
         source: nil,
         missing: [],
         editing: false,
         copy: nil,
         models: [],
         owners: []
       )}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, if(socket.assigns.current, do: socket, else: load(socket))}
  end

  defp load(socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "agent.definition", %{
           "agent" => socket.assigns.agent
         }) do
      {:ok, %{"definition" => definition} = answer} ->
        assign(socket,
          current: definition,
          source: answer["source"],
          missing: answer["missing"] || [],
          params: Form.params(@schema, definition)
        )

      {:error, error} ->
        socket
        |> assign(current: %{}, params: %{})
        |> flash(:error, error.message)
    end
  end

  @impl true
  def handle_event("change", %{"input" => params} = changed, socket),
    do: {:noreply, assign(socket, params: params, copy: socket.assigns.copy && changed)}

  def handle_event("change", _params, socket), do: {:noreply, socket}
  def handle_event("edit", _params, socket), do: {:noreply, edit(socket)}

  def handle_event("copy", _params, socket),
    do:
      {:noreply,
       socket
       |> edit()
       |> assign(copy: %{"agent_id" => socket.assigns.name <> "-2"})
       |> assign(owners: NewAgent.list_owners(socket.assigns.dashboard, socket.assigns.scope))}

  def handle_event("discard", _params, socket),
    do:
      {:noreply,
       assign(socket,
         editing: false,
         copy: nil,
         params: Form.params(@schema, socket.assigns.current)
       )}

  def handle_event("save", %{"agent_id" => name} = params, socket) do
    %{dashboard: dashboard, scope: scope} = socket.assigns

    with {:ok, definition} <- read(params["input"]),
         {:ok, id} <- NewAgent.create(dashboard, scope, params, definition) do
      to = WardrikWeb.path(dashboard, ["agents", id])

      socket =
        socket
        |> put_flash(:info, "Created #{String.trim(name)}.")
        |> push_navigate(to: to)

      {:noreply, socket}
    else
      {:error, error} -> {:noreply, flash(socket, :error, say(error))}
    end
  end

  def handle_event("save", params, socket) do
    with {:ok, definition} <- read(params["input"]),
         definition = Map.merge(definition, Map.take(socket.assigns.current, ["triggers"])),
         {:ok, _answer} <- define(socket, Map.put(definition, "agent", socket.assigns.agent)) do
      {:noreply,
       socket
       |> assign(current: nil, editing: false)
       |> load()
       |> flash(:info, "Saved the definition.")}
    else
      {:error, error} -> {:noreply, flash(socket, :error, say(error))}
    end
  end

  def handle_event(event, value, socket),
    do: {:noreply, assign(socket, :params, Form.handle(event, value, socket.assigns.params))}

  defp edit(socket), do: assign(socket, editing: true, models: socket.assigns.list_models.())

  defp say(%{message: message}), do: message
  defp say(message), do: message

  defp define(socket, input), do: Wardrik.Scope.run(socket.assigns.scope, "agent.define", input)

  defp read(params) do
    case Form.read(@schema, params || %{}) do
      {:ok, definition} -> {:ok, definition}
      :none -> {:ok, %{}}
      {:error, _why} = error -> error
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, common: @common, elsewhere: @elsewhere, schema: @schema)

    ~H"""
    <div>
      <div :if={@missing != []} class="flash info">
        Tools not available yet: {Enum.join(@missing, ", ")}. They become available when their MCP server or tool worker connects.
      </div>
      <form
        :if={@editing}
        id="definition-form"
        class="card"
        phx-change="change"
        phx-submit="save"
        phx-target={@myself}
      >
        <header>
          {if @copy, do: "New agent from #{@name}", else: "Definition"}
          <span class="actions">
            <button type="button" class="btn small" phx-click="discard" phx-target={@myself}>Discard</button>
            <button class="btn small primary">{if @copy, do: "Save as new agent", else: "Save"}</button>
          </span>
        </header>
        <div class="body">
          <NewAgent.fields :if={@copy} owners={@owners} params={@copy} />
          <p :if={@copy} class="sub">The new agent doesn't get this agent's triggers.</p>
          <Form.fields
            schema={@schema}
            params={@params}
            only={@common}
            target={@myself}
            models={@models}
          />
          <details class="group" open={false}>
            <summary>More settings</summary>
            <Form.fields
              schema={@schema}
              params={@params}
              except={@common ++ @elsewhere}
              target={@myself}
              models={@models}
            />
          </details>
        </div>
      </form>
      <div :if={!@editing && @current} class="card">
        <header>
          Definition
          <button :if={@source != "config"} class="btn small" phx-click="edit" phx-target={@myself}>
            Edit
          </button>
          <button :if={@source == "config"} class="btn small" phx-click="copy" phx-target={@myself}>
            Save as new agent
          </button>
        </header>
        <div class="body">
          <p :if={@source == "config"} class="sub">
            A file in <code>agents/</code> defines this agent, so it can't be changed here. Edit the
            file and run <code>wardrik reload</code>, or save a copy as a new agent.
          </p>
          <dl class="facts definition">
            <%= for name <- @common, value = @current[name], value not in [nil, "", []] do %>
              <dt>{name}</dt>
              <dd class={name == "instructions" && "prose"}>{show(value)}</dd>
            <% end %>
          </dl>
          <details class="group" style="margin: 14px 0 0">
            <summary>Full definition (JSON)</summary>
            <.json value={Map.drop(@current, ["triggers"])} />
          </details>
        </div>
      </div>
    </div>
    """
  end

  defp show(value) when is_list(value), do: Enum.join(value, ", ")
  defp show(value), do: value
end
