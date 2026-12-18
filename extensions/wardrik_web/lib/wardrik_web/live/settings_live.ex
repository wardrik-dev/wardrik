defmodule WardrikWeb.SettingsLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Form
  alias WardrikWeb.Owners
  alias WardrikWeb.SettingPage

  @impl true
  def mount(_params, _session, socket) do
    page = SettingPage.fetch!(socket.assigns.live_action)
    source = socket.assigns.dashboard.settings[page.key]

    socket =
      assign(socket,
        page: page,
        page_title: page.label,
        source: source,
        owners: [],
        owner: nil,
        counts: %{},
        items: [],
        params: %{},
        name: "",
        opened: nil,
        model_choices: [],
        saved: nil,
        error: nil
      )

    {:ok, if(source, do: describe(socket), else: socket)}
  end

  defp describe(%{assigns: %{source: {module, opts}, scope: scope}} = socket) do
    schema = module.schema(opts)

    common =
      if Code.ensure_loaded?(module) and function_exported?(module, :common, 1),
        do: module.common(opts),
        else: schema["required"] || []

    assign(socket,
      model_choices: list_model_choices(socket),
      owners: module.owners(scope, opts),
      columns: module.columns(opts),
      schema: schema,
      common: common
    )
  end

  @impl true
  def handle_params(_params, _uri, %{assigns: %{source: nil}} = socket), do: {:noreply, socket}

  def handle_params(params, _uri, socket) do
    owner = params["owner"] || List.first(socket.assigns.owners)

    socket =
      socket
      |> assign(owner: owner)
      |> close()
      |> load()

    {:noreply, socket}
  end

  @impl true
  def handle_event("owner", %{"owner" => owner}, socket) do
    to =
      WardrikWeb.path(socket.assigns.dashboard, [socket.assigns.page.path], %{"owner" => owner})

    {:noreply, push_patch(socket, to: to)}
  end

  def handle_event("change", changed, socket)
      when is_map_key(changed, "input") or is_map_key(changed, "name"),
      do:
        {:noreply,
         assign(socket,
           params: changed["input"] || %{},
           name: changed["name"] || socket.assigns.name
         )}

  def handle_event("dismiss", _params, socket), do: {:noreply, assign(socket, :saved, nil)}

  def handle_event("open", %{"name" => name}, socket) do
    item = Enum.find(socket.assigns.items, &(&1["name"] == name))
    {:noreply, open(socket, item)}
  end

  def handle_event("copy", _params, socket),
    do: {:noreply, assign(socket, opened: :copy, name: socket.assigns.name <> "-2")}

  def handle_event("close", _params, socket), do: {:noreply, close(socket)}

  def handle_event("save", form, socket) do
    %{source: {module, opts}, scope: scope, owner: owner, schema: schema} = socket.assigns
    name = String.trim(form["name"] || socket.assigns.name)
    params = Map.put(form["input"] || %{}, "name", name)

    with {:ok, input} <- read(schema, params, socket.assigns.page.noun),
         {:ok, saved} <- module.put(scope, owner, input, opts) do
      {:noreply,
       socket
       |> close()
       |> assign(saved: saved)
       |> clear_flash()
       |> put_flash(:info, "Saved #{name}.")
       |> load()}
    else
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("remove", %{"name" => name}, socket) do
    %{source: {module, opts}, scope: scope, owner: owner} = socket.assigns

    case module.remove(scope, owner, name, opts) do
      :ok -> {:noreply, load(put_flash(socket, :info, "Removed #{name}."))}
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event(event, value, socket),
    do: {:noreply, assign(socket, :params, Form.handle(event, value, socket.assigns.params))}

  @impl true
  def handle_info({WardrikWeb.Components, :flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  defp open(socket, item) do
    %{schema: schema, owner: owner} = socket.assigns
    values = item["input"] || Map.take(item, Map.keys(schema["properties"]))

    assign(socket,
      opened: if(changeable?(item, owner), do: :edit, else: :view),
      name: item["name"],
      params: Form.params(schema, values) || %{}
    )
  end

  defp list_model_choices(%{assigns: %{page: %{named: "model"}, models: list_models}}),
    do: list_models.()

  defp list_model_choices(_socket), do: []

  defp close(socket), do: assign(socket, opened: nil, name: "", params: %{})

  defp changeable?(item, owner),
    do: item["source"] != "config" and (item["owner"] || owner) == owner

  defp read(schema, params, noun) do
    case Form.read(schema, params) do
      :none -> {:error, "Fill in the #{noun}'s required fields."}
      read -> read
    end
  end

  defp load(%{assigns: %{source: {module, opts}, scope: scope, owner: owner}} = socket) do
    counts = Owners.count(socket.assigns.owners, &module.list(scope, &1, opts))

    case module.list(scope, owner, opts) do
      {:ok, items} -> assign(socket, items: items, counts: counts, error: nil)
      {:error, error} -> assign(socket, items: [], counts: counts, error: message(error))
    end
  end

  defp more?(schema, common) do
    schema["properties"]
    |> Map.keys()
    |> Enum.any?(&(&1 not in common))
  end

  defp title(opened, _name, noun) when opened in [nil, :copy], do: "New #{noun}"
  defp title(_opened, name, _noun), do: name

  defp cell(value) when is_list(value), do: Enum.join(value, " ")
  defp cell(nil), do: "—"
  defp cell(value) when is_binary(value), do: value
  defp cell(value), do: Jason.encode!(value)

  @impl true
  def render(%{source: nil} = assigns) do
    ~H"""
    <.head title={@page.label} lead={@page.lead} />
    <.off key={@page.key} behaviour={@page.behaviour} />
    """
  end

  def render(assigns) do
    ~H"""
    <.head title={@page.label} lead={@page.lead} />
    <.owner_picker owners={@owners} owner={@owner} counts={@counts} person={@scope.principal.id} />
    <div :if={@error} class="flash error" role="alert">{@error}</div>

    <div :if={!@error} class="card">
      <table class="list stack">
        <thead>
          <tr>
            <th>{String.capitalize(@page.named)}</th><th :for={{label, _key} <- @columns}>{label}</th><th>
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={item <- @items}>
            <td class="lead">
              <code>{item["name"]}</code>
              <div :if={item["owner"] && item["owner"] != @owner} class="sub">
                Belongs to {item["owner"]}
              </div>
            </td>
            <td :for={{label, key} <- @columns} data-label={label}>{cell(item[key])}</td>
            <td class="num">
              <span :if={item["source"] == "config"} class="sub">Set in configuration</span>
              <button class="btn small" phx-click="open" phx-value-name={item["name"]}>
                {if changeable?(item, @owner), do: "Edit", else: "View"}
              </button>
              <button
                :if={changeable?(item, @owner)}
                class="btn small danger"
                phx-click="remove"
                phx-value-name={item["name"]}
                data-confirm={"Remove #{item["name"]}?"}
              >
                Remove
              </button>
            </td>
          </tr>
        </tbody>
      </table>
      <div :if={@items == []} class="empty">No {@page.noun}s{@owner && " for #{@owner}"}.</div>
    </div>

    <div :if={@saved} class="card">
      <header>
        Saved <button class="btn small" phx-click="dismiss">Done</button>
      </header>
      <div class="body"><.json value={@saved} /></div>
    </div>

    <form :if={!@error} id="settings-form" class="card" phx-change="change" phx-submit="save">
      <header>
        {title(@opened, @name, @page.noun)}
        <button :if={@opened} type="button" class="btn small" phx-click="close">Close</button>
      </header>
      <div class="body">
        <p :if={@opened == :view} class="sub">
          You can't change {@name} here.
          <span :if={@page.copies}>Save a copy under a new name instead.</span>
        </p>
        <fieldset disabled={@opened == :view}>
          <div class="field">
            <label for="f-setting-name"><code>{@page.named}</code><span class="req">required</span></label>
            <Form.model_picker
              :if={@model_choices != [] and @opened in [nil, :copy]}
              id="f-setting-name"
              name="name"
              value={@name}
              models={@model_choices}
            />
            <input
              :if={@model_choices == [] or @opened not in [nil, :copy]}
              id="f-setting-name"
              type="text"
              name="name"
              value={@name}
              readonly={@opened == :edit}
              autocomplete="off"
            />
          </div>
          <Form.fields schema={@schema} params={@params} only={@common -- ["name"]} />
          <details :if={more?(@schema, @common)} class="group">
            <summary><b>More settings</b></summary>
            <Form.fields schema={@schema} params={@params} except={["name" | @common]} />
          </details>
        </fieldset>
        <button
          :if={@opened == :view and @page.copies}
          type="button"
          class="btn primary"
          phx-click="copy"
        >
          Save as new
        </button>
        <button :if={@opened != :view} class="btn primary">
          {if @opened == :edit, do: "Save", else: "Save #{@page.noun}"}
        </button>
      </div>
    </form>

    <.panels
      :if={!@error}
      dashboard={@dashboard}
      slot={@page.key}
      scope={@scope}
      assigns={%{owner: @owner}}
    />
    """
  end
end
