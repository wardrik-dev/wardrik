defmodule WardrikWeb.SettingsLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Follow
  alias WardrikWeb.Form
  alias WardrikWeb.Owners
  alias WardrikWeb.PageChat
  alias WardrikWeb.SettingPage
  alias WardrikWeb.Timeline

  @impl true
  def mount(_params, _session, socket) do
    page = SettingPage.fetch!(socket.assigns.live_action)
    source = socket.assigns.dashboard.settings[page.key]

    socket =
      socket
      |> assign(
        page: page,
        page_title: page.label,
        source: source,
        owners: [],
        names: %{},
        owner: nil,
        sections: [],
        problems: [],
        items: [],
        params: %{},
        name: "",
        opened: nil,
        model_choices: [],
        saved: nil,
        call: nil,
        save_tool: nil,
        starters: [],
        test_label: nil,
        testing: nil
      )
      |> PageChat.init()

    {:ok, if(source, do: describe(socket), else: socket)}
  end

  defp describe(%{assigns: %{source: {module, opts}, scope: scope}} = socket) do
    schema = module.schema(opts)

    common =
      if Code.ensure_loaded?(module) and function_exported?(module, :common, 1),
        do: module.common(opts),
        else: schema["required"] || []

    save_tool =
      if function_exported?(module, :save_tool, 1),
        do: module.save_tool(opts)

    test_label =
      if function_exported?(module, :test_label, 1),
        do: module.test_label(opts)

    assign(socket,
      model_choices: list_model_choices(socket),
      owners: module.owners(scope, opts),
      names: Owners.read_names(socket.assigns.dashboard, scope),
      columns: module.columns(opts),
      schema: schema,
      common: common,
      save_tool: save_tool,
      starters: list_starters(schema),
      test_label: test_label
    )
  end

  defp list_starters(schema) do
    schema
    |> Map.get("examples", [])
    |> Enum.filter(&Map.has_key?(&1, "name"))
  end

  @impl true
  def handle_params(_params, _uri, %{assigns: %{source: nil}} = socket), do: {:noreply, socket}

  def handle_params(params, _uri, socket) do
    %{owners: owners, scope: scope} = socket.assigns
    owner = params["owner"] || Owners.choose_owner(owners, scope.principal.id)

    socket =
      socket
      |> assign(owner: owner)
      |> close()
      |> load()

    {:noreply, socket}
  end

  @impl true
  def handle_event("change", changed, socket)
      when is_map_key(changed, "input") or is_map_key(changed, "name"),
      do: {:noreply, take_change(socket, changed)}

  def handle_event("dismiss", _params, socket), do: {:noreply, assign(socket, :saved, nil)}

  def handle_event("open", %{"name" => name} = params, socket) do
    socket = choose(socket, Map.get(params, "owner", socket.assigns.owner))
    item = Enum.find(socket.assigns.items, &(&1["name"] == name))
    {:noreply, open(socket, item)}
  end

  def handle_event("copy", _params, socket),
    do: {:noreply, assign(socket, opened: :copy, name: socket.assigns.name <> "-2")}

  def handle_event("close", _params, socket), do: {:noreply, close(socket)}

  def handle_event("start", %{"name" => name}, socket) do
    %{starters: starters, schema: schema} = socket.assigns
    starter = Enum.find(starters, &(&1["name"] == name))
    values = Map.delete(starter, "name")
    {:noreply, assign(socket, opened: nil, name: name, params: Form.params(schema, values))}
  end

  def handle_event("test", %{"name" => name} = params, socket) do
    socket
    |> choose(Map.get(params, "owner", socket.assigns.owner))
    |> test(name)
    |> then(&{:noreply, &1})
  end

  def handle_event("chat-open", _params, socket), do: {:noreply, PageChat.open(socket)}
  def handle_event("chat-close", _params, socket), do: {:noreply, PageChat.close(socket)}

  def handle_event("chat-new", _params, socket) do
    socket =
      socket
      |> assign(:call, nil)
      |> PageChat.start()

    {:noreply, socket}
  end

  def handle_event(event, %{"content" => content}, socket) when event in ~w(ask chat-prompt),
    do: {:noreply, PageChat.ask(socket, content, describe_page(socket))}

  def handle_event(event, params, socket) when event in ~w(approve deny older),
    do: {:noreply, Timeline.handle_event(event, params, socket)}

  def handle_event("discard", _params, %{assigns: %{call: %{state: {:waiting, id}}}} = socket) do
    reason = "The person discarded the form on the page."

    {:noreply,
     socket
     |> close()
     |> then(&Timeline.handle_event("deny", %{"interrupt" => id, "reason" => reason}, &1))}
  end

  def handle_event("save", form, %{assigns: %{call: %{state: {:waiting, id}} = call}} = socket) do
    if unchanged?(form, call, socket) do
      {:noreply, Timeline.handle_event("approve", %{"interrupt" => id}, socket)}
    else
      reason = "The person changed the form on the page and saved their own version."
      denied = Timeline.handle_event("deny", %{"interrupt" => id, "reason" => reason}, socket)
      handle_event("save", form, assign(denied, :call, nil))
    end
  end

  def handle_event("save", form, socket) do
    %{source: {module, opts}, scope: scope, schema: schema} = socket.assigns
    owner = Map.get(form, "owner", socket.assigns.owner)

    name =
      form
      |> Map.get("name", socket.assigns.name)
      |> String.trim()

    params = Map.put(form["input"] || %{}, "name", name)

    with {:ok, input} <- read(schema, params, socket.assigns.page.noun),
         {:ok, saved} <- module.put(scope, owner, input, opts) do
      {:noreply,
       socket
       |> close()
       |> assign(saved: saved)
       |> clear_flash()
       |> put_flash(:info, "Saved #{name}.")
       |> load()
       |> test_saved(name)}
    else
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("remove", %{"name" => name} = params, socket) do
    %{source: {module, opts}, scope: scope} = socket.assigns
    owner = Map.get(params, "owner", socket.assigns.owner)

    case module.remove(scope, owner, name, opts) do
      :ok -> {:noreply, load(put_flash(socket, :info, "Removed #{name}."))}
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event(event, value, socket),
    do: {:noreply, assign(socket, :params, Form.handle(event, value, socket.assigns.params))}

  @impl true
  def handle_async(:test, {:ok, {name, result}}, socket) do
    socket = assign(socket, :testing, nil)

    case result do
      {:ok, message} -> {:noreply, put_flash(socket, :info, message)}
      {:error, error} -> {:noreply, put_flash(socket, :error, "#{name}: #{message(error)}")}
    end
  end

  def handle_async(:test, {:exit, _reason}, socket) do
    name = socket.assigns.testing

    {:noreply,
     socket
     |> assign(:testing, nil)
     |> put_flash(:error, "The test of #{name} stopped before it finished. Try it again.")}
  end

  @impl true
  def handle_info({WardrikWeb.Components, :flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  def handle_info({Follow, _message} = message, socket) do
    tool = socket.assigns.save_tool

    reload = fn socket ->
      socket
      |> PageChat.reload(tool)
      |> PageChat.show_call(&take_call/2)
    end

    put = fn change, socket ->
      change
      |> PageChat.put_change(socket, tool)
      |> PageChat.show_call(&take_call/2)
    end

    {:noreply, Follow.handle(message, socket, reload, on_event: put)}
  end

  defp take_call(socket, call) do
    socket
    |> fill(call)
    |> assign(:call, call)
    |> open_saved(call.state)
  end

  defp fill(%{assigns: %{call: %{id: id}}} = socket, %{id: id}), do: socket

  defp fill(socket, %{arguments: arguments}) do
    socket = switch_owner(socket, arguments["owner"])
    name = arguments["name"] || ""
    values = Map.drop(arguments, ["owner", "name"])
    known = Enum.any?(socket.assigns.items, &(&1["name"] == name))

    assign(socket,
      opened: if(known, do: :edit, else: nil),
      name: name,
      params: Form.params(socket.assigns.schema, values)
    )
  end

  defp take_change(socket, changed) do
    assign(socket,
      params: Map.get(changed, "input", %{}),
      name: Map.get(changed, "name", socket.assigns.name),
      owner: Map.get(changed, "owner", socket.assigns.owner)
    )
  end

  defp switch_owner(%{assigns: %{owner: owner}} = socket, owner), do: socket
  defp switch_owner(socket, nil), do: socket

  defp switch_owner(socket, owner) do
    if owner in socket.assigns.owners,
      do: choose(socket, owner),
      else: socket
  end

  defp choose(%{assigns: %{sections: sections}} = socket, owner),
    do: assign(socket, owner: owner, items: Owners.find_items(sections, owner))

  defp open_saved(socket, :ok) do
    socket = load(socket)
    item = Enum.find(socket.assigns.items, &(&1["name"] == socket.assigns.name))
    if item, do: open(socket, item), else: socket
  end

  defp open_saved(socket, _state), do: socket

  defp unchanged?(form, %{arguments: arguments}, %{assigns: %{schema: schema}} = socket) do
    name = String.trim(form["name"] || socket.assigns.name)
    sent = Form.read(schema, form["input"] || %{})

    called =
      arguments
      |> Map.drop(["owner", "name"])
      |> then(&Form.params(schema, &1))
      |> then(&Form.read(schema, &1))

    name == (arguments["name"] || "") and sent == called
  end

  defp describe_page(socket) do
    %{page: page, owner: owner, sections: sections, save_tool: tool} = socket.assigns

    [
      "The person is writing from the dashboard's #{page.label} page.",
      describe_owner(owner),
      describe_sections(sections, page),
      describe_form(socket.assigns),
      describe_tool(tool, page, owner)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp describe_owner(nil), do: nil

  defp describe_owner(owner),
    do: "The page lists every owner's items. The form saves for the #{owner} owner."

  defp describe_sections(sections, page) do
    Enum.map_join(sections, " ", &describe_section(&1, page))
  end

  defp describe_section(%{owner: owner, items: []}, page),
    do: "The #{owner} owner has no #{page.noun}s."

  defp describe_section(%{owner: owner, items: items}, page) do
    names = Enum.map_join(items, ", ", & &1["name"])
    "The #{owner} owner has these #{page.noun}s: #{names}."
  end

  defp describe_tool(nil, _page, _owner), do: nil

  defp describe_tool(tool, page, owner) do
    "To add or change a #{page.noun} for the person, call #{tool} with the owner #{owner}. " <>
      "The page fills in its form from your call and shows the result."
  end

  defp describe_form(%{opened: nil, params: params} = assigns) when params == %{},
    do: describe_values(assigns, "The form for a new #{assigns.page.noun} is empty.")

  defp describe_form(%{opened: nil} = assigns) do
    name = describe_name(assigns.name)
    said = "The person is filling in the form for a new #{assigns.page.noun}#{name}."
    describe_values(assigns, said)
  end

  defp describe_form(%{opened: :copy} = assigns),
    do: describe_values(assigns, "The person is saving a copy of an item as #{assigns.name}.")

  defp describe_form(%{opened: :view} = assigns),
    do: "The person has #{assigns.name} open. The page doesn't let the person change it."

  defp describe_form(assigns),
    do: describe_values(assigns, "The person has #{assigns.name} open in the form.")

  defp describe_name(""), do: ""
  defp describe_name(name), do: " named #{name}"

  defp describe_values(%{schema: schema, params: params}, said) do
    case Form.read(schema, params) do
      {:ok, values} when values != %{} ->
        json =
          values
          |> Map.reject(fn {key, _value} -> schema["properties"][key]["writeOnly"] end)
          |> Jason.encode!()

        said <> " The form holds these unsaved values: " <> json <> "."

      _none ->
        said
    end
  end

  defp open(socket, item) do
    %{schema: schema} = socket.assigns
    values = item["input"] || Map.take(item, Map.keys(schema["properties"]))

    assign(socket,
      opened: if(changeable?(item), do: :edit, else: :view),
      name: item["name"],
      params: Form.params(schema, values) || %{}
    )
  end

  defp list_model_choices(%{assigns: %{page: %{named: "model"}, models: list_models}}),
    do: list_models.()

  defp list_model_choices(_socket), do: []

  defp close(socket), do: assign(socket, opened: nil, name: "", params: %{})

  defp test_saved(%{assigns: %{test_label: nil}} = socket, _name), do: socket
  defp test_saved(socket, name), do: test(socket, name)

  defp test(%{assigns: %{testing: nil}} = socket, name) do
    %{source: {module, opts}, scope: scope, owner: owner} = socket.assigns

    socket
    |> assign(:testing, name)
    |> start_async(:test, fn -> {name, module.test(scope, owner, name, opts)} end)
  end

  defp test(socket, _name), do: socket

  defp changeable?(item), do: item["source"] != "config"

  defp read(schema, params, noun) do
    case Form.read(schema, params) do
      :none -> {:error, "Fill in the #{noun}'s required fields."}
      read -> read
    end
  end

  defp load(%{assigns: %{source: {module, opts}, scope: scope} = assigns} = socket) do
    list = &list_own(module, scope, &1, opts)

    {sections, problems} =
      Owners.group(assigns.owners, list, person: scope.principal.id, names: assigns.names)

    socket
    |> assign(sections: sections, problems: problems)
    |> choose(assigns.owner)
  end

  defp list_own(module, scope, owner, opts) do
    with {:ok, items} <- module.list(scope, owner, opts),
         do: {:ok, Enum.filter(items, &((&1["owner"] || owner) == owner))}
  end

  defp more?(schema, common) do
    schema["properties"]
    |> Map.keys()
    |> Enum.any?(&(&1 not in common))
  end

  defp title(opened, _name, noun) when opened in [nil, :copy], do: "New #{noun}"
  defp title(_opened, name, _noun), do: name

  defp choose_prompts(%{empty: prompts}, [], nil), do: prompts
  defp choose_prompts(%{open: prompts}, _items, opened) when opened != nil, do: prompts
  defp choose_prompts(prompts, _items, _opened), do: Map.get(prompts, :any, [])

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
    <.problems problems={@problems} />
    <div class="card owner-list">
      <section
        :for={section <- @sections}
        id={"settings-" <> Owners.name_id(section)}
        class="owner-section"
      >
        <.owner_heading :if={length(@sections) > 1} section={section} />
        <table :if={section.items != []} class="list stack">
          <thead>
            <tr>
              <th>{String.capitalize(@page.named)}</th><th :for={{label, _key} <- @columns}>
                {label}
              </th><th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={item <- section.items}>
              <td class="lead"><code>{item["name"]}</code></td>
              <td :for={{label, key} <- @columns} data-label={label}>{cell(item[key])}</td>
              <td class="num">
                <span :if={item["source"] == "config"} class="sub">Set in configuration</span>
                <button
                  :if={@test_label}
                  class="btn small"
                  phx-click="test"
                  phx-value-name={item["name"]}
                  phx-value-owner={section.owner}
                  disabled={@testing != nil}
                >
                  {if @testing == item["name"], do: "Testing…", else: @test_label}
                </button>
                <button
                  class="btn small"
                  phx-click="open"
                  phx-value-name={item["name"]}
                  phx-value-owner={section.owner}
                >
                  {if changeable?(item), do: "Edit", else: "View"}
                </button>
                <button
                  :if={changeable?(item)}
                  class="btn small danger"
                  phx-click="remove"
                  phx-value-name={item["name"]}
                  phx-value-owner={section.owner}
                  data-confirm={"Remove #{item["name"]}?"}
                >
                  Remove
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </section>
      <div :if={@testing} class="sub" role="status">
        <span class="dot-pulse" aria-hidden="true"></span>
        Testing {@testing}. The first test of a {@page.noun} can take a few minutes.
      </div>
    </div>

    <div :if={@saved} class="card">
      <header>
        Saved <button class="btn small" phx-click="dismiss">Done</button>
      </header>
      <div class="body"><.json value={@saved} /></div>
    </div>

    <form
      id="settings-form"
      class={["card", @call && "assisted"]}
      data-call={PageChat.name_call(@call)}
      phx-change="change"
      phx-submit="save"
    >
      <header>
        {title(@opened, @name, @page.noun)}
        <button :if={@opened} type="button" class="btn small" phx-click="close">Close</button>
      </header>
      <div class="body">
        <div :if={@call} id="settings-call" class="call" role="status">
          <span
            :if={PageChat.name_call(@call) in ~w(working saving)}
            class="dot-pulse"
            aria-hidden="true"
          ></span>
          {PageChat.describe_call(@call, @page.noun)}
          <button
            :if={PageChat.name_call(@call) == "waiting"}
            type="button"
            class="btn small"
            phx-click="discard"
          >
            Discard
          </button>
        </div>
        <div :if={@starters != [] and @opened == nil} class="field">
          <span class="sub">Start from</span>
          <button
            :for={starter <- @starters}
            type="button"
            class="btn small"
            phx-click="start"
            phx-value-name={starter["name"]}
          >
            {starter["name"]}
          </button>
        </div>
        <p :if={@opened == :view} class="sub">
          You can't change {@name} here.
          <span :if={@page.copies}>Save a copy under a new name instead.</span>
        </p>
        <fieldset disabled={@opened == :view}>
          <div :if={@opened in [nil, :copy] and length(@sections) > 1} class="field">
            <.owner_select id="f-setting-owner" sections={@sections} owner={@owner} />
          </div>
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
      dashboard={@dashboard}
      slot={@page.key}
      scope={@scope}
      assigns={%{owner: @owner}}
    />

    <PageChat.toggle chat={@chat} open={@chat_open} />
    <PageChat.drawer
      timezone={@timezone}
      chat={@chat}
      open={@chat_open}
      items={@streams.items}
      more={@more}
      shown={@shown}
      working={@chat_working}
      links={PageChat.list_links(@dashboard, @input)}
      prompts={choose_prompts(@page.prompts, Enum.flat_map(@sections, & &1.items), @opened)}
    />
    """
  end
end
