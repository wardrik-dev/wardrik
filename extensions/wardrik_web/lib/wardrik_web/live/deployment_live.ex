defmodule WardrikWeb.DeploymentLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Deployment
  alias WardrikWeb.DeploymentForm
  alias WardrikWeb.Form
  alias WardrikWeb.PageChat

  @prompts [
    "What does each setting here do?",
    "Which settings should I change to run more agents?"
  ]

  @sections [
    %{id: "deployment", title: "Deployment", fields: ~w(name timezone)},
    %{
      id: "capacity",
      title: "Capacity",
      fields: ~w(max_per_node max_memory max_cpu hibernate_after)
    },
    %{
      id: "timeouts",
      title: "Timeouts and history",
      fields: ~w(idle_timeout approval_timeout retention)
    },
    %{
      id: "defaults",
      title: "Agent defaults",
      fields:
        ~w(model notify tools policy timeout max_iterations attempts max_wait on_exhausted compaction digest channels knowledge keep_reasoning tools_on_demand temperature max_tokens reasoning_effort)
    },
    %{
      id: "traffic",
      title: "Model traffic",
      fields: ~w(max_per_provider max_concurrency limits fallbacks wait failures within open_for)
    },
    %{id: "endpoints", title: "Model endpoints", fields: ~w(endpoints)},
    %{id: "computers", title: "Computers", fields: ~w(media prefix base_url)},
    %{id: "services", title: "Services", fields: ~w(services)},
    %{id: "events", title: "Events", fields: ~w(url types)},
    %{id: "orgs", title: "Orgs and shared workspaces", fields: ~w(orgs shared)}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Settings", form: nil, params: %{}, saved: %{})
     |> assign(config: %{}, problem: nil, error: nil, notice: nil)
     |> assign(choices: socket.assigns.models.())
     |> load()
     |> PageChat.attach(&describe_chat/1)}
  end

  @impl true
  def handle_params(%{"saved" => _}, _uri, %{assigns: %{notice: nil}} = socket) do
    notice = {:info, "Saved. The deployment uses the new settings."}
    {:noreply, assign(socket, notice: notice)}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp load(socket) do
    case run(socket, "config.read", %{}) do
      {:ok, settings} -> show(socket, settings)
      {:error, error} -> assign(socket, error: error.message)
    end
  end

  defp show(socket, settings) do
    form = DeploymentForm.new(settings["schema"])

    config =
      form
      |> DeploymentForm.list(settings["config"])
      |> Map.new()

    assign(socket,
      form: form,
      saved: settings["saved"],
      params: DeploymentForm.fill(form, settings["saved"]),
      config: config,
      problem: settings["problem"]
    )
  end

  defp run(%{assigns: %{dashboard: dashboard, scope: scope}}, operation, input),
    do: Deployment.run(dashboard, scope, operation, input)

  @impl true
  def handle_event("change", params, socket),
    do: {:noreply, assign(socket, params: params["input"] || %{}, notice: nil)}

  def handle_event("save", params, socket) do
    params = params["input"] || %{}
    socket = assign(socket, params: params)

    case DeploymentForm.read(socket.assigns.form, params) do
      {:ok, settings} -> {:noreply, save(socket, settings)}
      {:error, why} -> {:noreply, assign(socket, notice: {:error, why})}
    end
  end

  def handle_event("reload", _params, socket) do
    result = Wardrik.Scope.run(socket.assigns.scope, "deployment.reload", %{})
    {:noreply, show_reloaded(socket, result)}
  end

  def handle_event(event, value, socket),
    do: {:noreply, assign(socket, params: Form.handle(event, value, socket.assigns.params))}

  defp show_reloaded(socket, {:ok, %{"problems" => []}}),
    do:
      put_flash(
        socket,
        :info,
        "Read the files again. If a policy or a setting outside models changed, the deployment is restarting."
      )

  defp show_reloaded(socket, {:ok, %{"problems" => problems}}),
    do: put_flash(socket, :error, Enum.map_join(problems, " ", &"The deployment #{&1}"))

  defp show_reloaded(socket, {:error, error}), do: put_flash(socket, :error, error.message)

  defp save(%{assigns: %{saved: saved}} = socket, saved),
    do: assign(socket, notice: {:info, "Nothing changed, so the deployment keeps running."})

  defp save(socket, settings) do
    case run(socket, "config.save", settings) do
      {:ok, settings} ->
        path = WardrikWeb.path(socket.assigns.dashboard, ["settings"], %{"saved" => "true"})

        socket
        |> show(settings)
        |> assign(notice: {:info, "Saved. The deployment is applying the new settings."})
        |> push_patch(to: path)

      {:error, error} ->
        assign(socket, notice: {:error, error.message})
    end
  end

  defp describe_chat(%{assigns: assigns}) do
    [
      "The person is writing from the dashboard's Settings page. It shows how much this deployment takes on, how its agents call models, and where their computers keep what they share. Saving a change there restarts the deployment on every node, unless only model settings changed.",
      describe_problem(assigns.error, assigns.problem),
      describe_settings(
        "config.yaml sets these, and the page can't change them:",
        assigns.config
      ),
      describe_settings("The page saved these:", list_saved(assigns.form, assigns.saved))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp describe_problem(nil, nil), do: nil

  defp describe_problem(nil, problem),
    do: "The deployment runs without the settings saved here, because #{problem}"

  defp describe_problem(error, _problem), do: "The page couldn't read the settings: #{error}"

  defp list_saved(nil, _saved), do: []
  defp list_saved(form, saved), do: DeploymentForm.list(form, saved)

  defp describe_settings(_title, settings) when settings in [[], %{}], do: nil

  defp describe_settings(title, settings) do
    settings
    |> Enum.map(fn {field, value} -> "- #{field}: #{format(value)}" end)
    |> PageChat.describe_list(title)
  end

  defp list_editable(section, config),
    do: Enum.reject(section.fields, &(is_map_key(config, &1) and not DeploymentForm.rows?(&1)))

  defp list_fixed(section, config),
    do: for(field <- section.fields, is_map_key(config, field), do: {field, config[field]})

  defp format(values) when is_list(values), do: Enum.map_join(values, ", ", &format/1)
  defp format(row) when is_map(row), do: Enum.map_join(row, " ", &format_column/1)
  defp format(value), do: to_string(value)

  defp format_column({key, value}) do
    values = List.wrap(value)
    "#{key}: #{Enum.join(values, ", ")}"
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, sections: @sections, prompts: @prompts)

    ~H"""
    <.head
      title="Settings"
      lead="How much this deployment takes on, how its agents call models, and where their computers keep what they share. The deployment reads these settings as it starts, so saving a change restarts it on every node. That takes a few seconds, and agents then go on with their work."
    >
      <:actions>
        <button
          :if={!@error}
          class="btn"
          phx-click="reload"
          data-confirm="Read config.yaml, policies and agent files again? If config.yaml or a policy changed, the deployment restarts."
        >
          Reload files
        </button>
      </:actions>
    </.head>
    <div :if={@error} class="flash error" role="alert">{@error}</div>
    <div :if={@problem} id="settings-problem" class="flash error" role="alert">
      The deployment runs without the settings saved here, because {@problem}
    </div>

    <form :if={!@error} id="settings-form" phx-change="change" phx-submit="save">
      <section :for={section <- @sections} id={"settings-" <> section.id} class="card">
        <header>{section.title}</header>
        <div class="body">
          <Form.fields
            schema={@form.schema}
            params={@params}
            only={list_editable(section, @config)}
            models={@choices}
          />
          <div :for={{field, value} <- list_fixed(section, @config)} class="field">
            <label><code>{field}</code></label>
            <div>{format(value)}</div>
            <div class="hint">Set in configuration. To change it, edit config.yaml.</div>
          </div>
        </div>
      </section>
      <div
        :if={@notice}
        id="settings-notice"
        class={["flash", to_string(elem(@notice, 0))]}
        role={if(elem(@notice, 0) == :error, do: "alert", else: "status")}
      >
        {elem(@notice, 1)}
      </div>
      <button class="btn primary">Save and restart</button>
    </form>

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
      prompts={@prompts}
      hint="The assistant sees these settings. Ask it what one does or what to change."
    />
    """
  end
end
