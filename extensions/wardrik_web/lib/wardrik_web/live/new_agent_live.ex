defmodule WardrikWeb.NewAgentLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.DefinitionComponent
  alias WardrikWeb.Form
  alias WardrikWeb.NewAgent

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> assign(page_title: "New agent", named: %{}, params: %{}, error: nil)
       |> assign(owners: NewAgent.list_owners(socket.assigns.dashboard, socket.assigns.scope))
       |> assign(choices: socket.assigns.models.())}

  @impl true
  def handle_event("change", params, socket),
    do: {:noreply, assign(socket, named: params, params: params["input"] || %{})}

  def handle_event("create", params, socket) do
    %{dashboard: dashboard, scope: scope} = socket.assigns
    schema = DefinitionComponent.schema()

    with {:ok, definition} <- definition(Form.read(schema, params["input"] || %{})),
         {:ok, id} <- NewAgent.create(dashboard, scope, params, definition) do
      {:noreply,
       socket
       |> put_flash(:info, "Created #{String.trim(params["agent_id"])}.")
       |> push_navigate(to: WardrikWeb.path(dashboard, ["agents", id], %{"tab" => "definition"}))}
    else
      {:error, %{message: message}} -> {:noreply, assign(socket, error: message)}
      {:error, message} -> {:noreply, assign(socket, error: message)}
    end
  end

  def handle_event(event, value, socket),
    do: {:noreply, assign(socket, :params, Form.handle(event, value, socket.assigns.params))}

  defp definition({:ok, definition}), do: {:ok, definition}
  defp definition(:none), do: {:ok, %{}}
  defp definition({:error, _why} = error), do: error

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, schema: DefinitionComponent.schema(), common: DefinitionComponent.common())

    ~H"""
    <.head title="New agent" lead="Create an agent from a definition.">
      <:crumb><.link navigate={WardrikWeb.path(@dashboard, [])}>Agents</.link> /</:crumb>
    </.head>
    <div :if={@error} class="flash error" role="alert">{@error}</div>
    <form id="new-agent" class="card" phx-change="change" phx-submit="create">
      <div class="body">
        <NewAgent.fields owners={@owners} params={@named} />
        <Form.fields schema={@schema} params={@params} only={@common} models={@choices} />
        <details class="group">
          <summary><b>More settings</b></summary>
          <Form.fields
            schema={@schema}
            params={@params}
            except={@common ++ ["agent"]}
            models={@choices}
          />
        </details>
        <button class="btn primary">Create agent</button>
      </div>
    </form>
    """
  end
end
