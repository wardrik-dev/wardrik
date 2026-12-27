defmodule WardrikWeb.TriggersComponent do
  @moduledoc false
  use Phoenix.LiveComponent

  import WardrikWeb.Components

  alias WardrikWeb.Form

  @schema WardrikProtocol.operation("agent.trigger_set").input
  # The page sets the agent. The `trigger` field holds the name.
  @elsewhere ~w(agent name)

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket,
         triggers: nil,
         next_runs: %{},
         paused: %{},
         last_runs: %{},
         editing: nil,
         params: %{}
       )}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, if(socket.assigns.triggers, do: socket, else: load(socket))}
  end

  defp load(socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "agent.definition", %{
           "agent" => socket.assigns.agent
         }) do
      {:ok, %{"definition" => definition} = answer} ->
        assign(socket,
          triggers: definition["triggers"] || [],
          next_runs: answer["next_runs"] || %{},
          paused: answer["paused"] || %{},
          last_runs: read_last_runs(socket.assigns)
        )

      {:error, error} ->
        socket
        |> assign(triggers: [])
        |> flash(:error, error.message)
    end
  end

  defp read_last_runs(%{scope: scope, agent: agent}) do
    input = %{"agent" => agent, "all_conversations" => true}

    case Wardrik.Scope.run(scope, "agent.runs", input) do
      {:ok, %{"runs" => runs}} ->
        runs
        |> Enum.flat_map(&pair_triggers/1)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {name, started} -> {name, summarize(started)} end)

      {:error, _error} ->
        %{}
    end
  end

  defp pair_triggers(run), do: for(name <- run["triggers"] || [], do: {name, run})

  defp summarize([last | _older] = runs) do
    failing = Enum.find_index(runs, &(&1["status"] != "failed")) || length(runs)

    %{"run" => last, "failing" => failing}
  end

  @impl true
  def handle_event("new", _params, socket),
    do: {:noreply, assign(socket, editing: :new, params: %{})}

  def handle_event("edit", %{"name" => name}, socket) do
    trigger = Enum.find(socket.assigns.triggers, &(&1["name"] == name))
    params = Form.params(@schema, Map.put(trigger, "trigger", name))
    {:noreply, assign(socket, editing: name, params: params)}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, editing: nil, params: %{})}

  def handle_event("change", %{"input" => params}, socket),
    do: {:noreply, assign(socket, :params, params)}

  def handle_event("save", %{"input" => params}, socket) do
    with {:ok, trigger} <- read(params),
         {:ok, _answer} <-
           Wardrik.Scope.run(
             socket.assigns.scope,
             "agent.trigger_set",
             Map.put(trigger, "agent", socket.assigns.agent)
           ) do
      # A rename saves the trigger under its new name. Remove the old one.
      if is_binary(socket.assigns.editing) and socket.assigns.editing != trigger["trigger"],
        do: remove(socket, socket.assigns.editing)

      {:noreply,
       socket
       |> assign(editing: nil, triggers: nil)
       |> load()
       |> flash(:info, "Saved #{trigger["trigger"]}.")}
    else
      {:error, %{message: message}} -> {:noreply, flash(socket, :error, message)}
      {:error, message} -> {:noreply, flash(socket, :error, message)}
    end
  end

  def handle_event("remove", %{"name" => name}, socket) do
    case remove(socket, name) do
      {:ok, _answer} ->
        socket =
          socket
          |> assign(triggers: nil)
          |> load()
          |> flash(:info, "Removed #{name}.")

        {:noreply, socket}

      {:error, error} ->
        {:noreply, flash(socket, :error, error.message)}
    end
  end

  def handle_event("pause", %{"name" => name}, socket),
    do: {:noreply, change(socket, "agent.trigger_pause", name, "Paused #{name}.")}

  def handle_event("resume", %{"name" => name}, socket),
    do: {:noreply, change(socket, "agent.trigger_resume", name, "Resumed #{name}.")}

  def handle_event(event, value, socket),
    do: {:noreply, assign(socket, :params, Form.handle(event, value, socket.assigns.params))}

  defp change(socket, operation, name, done) do
    input = %{"agent" => socket.assigns.agent, "trigger" => name}

    case Wardrik.Scope.run(socket.assigns.scope, operation, input) do
      {:ok, _answer} ->
        socket
        |> assign(triggers: nil)
        |> load()
        |> flash(:info, done)

      {:error, error} ->
        flash(socket, :error, error.message)
    end
  end

  defp next_run(_trigger, _next_at, %{"reason" => "failures"}), do: "paused after failures"
  defp next_run(_trigger, _next_at, %{}), do: "paused"
  defp next_run(%{"webhook" => _}, _next_at, nil), do: "on request"
  defp next_run(_trigger, next_at, nil), do: ago(next_at)

  defp remove(socket, name),
    do:
      Wardrik.Scope.run(socket.assigns.scope, "agent.trigger_remove", %{
        "agent" => socket.assigns.agent,
        "trigger" => name
      })

  defp read(params) do
    case Form.read(@schema, params) do
      {:ok, %{"trigger" => _name} = trigger} -> {:ok, trigger}
      {:ok, _trigger} -> {:error, "Enter a trigger name."}
      :none -> {:error, "Enter a trigger name."}
      {:error, _why} = error -> error
    end
  end

  defp kind(%{"webhook" => _}), do: "webhook"
  defp kind(%{"feed" => _}), do: "feed"
  defp kind(%{"at" => _}), do: "once"
  defp kind(_trigger), do: "clock"

  defp when_text(%{"webhook" => _} = trigger, agent),
    do: "POST /v1/hooks/#{URI.encode(agent, &URI.char_unreserved?/1)}/#{trigger["name"]}"

  defp when_text(%{"feed" => feed} = trigger, _agent) do
    urls =
      feed
      |> List.wrap()
      |> Enum.join(", ")

    join_every(urls, trigger)
  end

  defp when_text(trigger, _agent) do
    [trigger["every"] || trigger["at"], trigger["timezone"]]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp short_when(%{"feed" => feed} = trigger, _agent) do
    urls =
      feed
      |> List.wrap()
      |> Enum.map_join(", ", &shorten_url/1)

    join_every(urls, trigger)
  end

  defp short_when(trigger, agent), do: when_text(trigger, agent)

  defp join_every(text, %{"every" => every}), do: "#{text} · every #{every}"
  defp join_every(text, _trigger), do: text

  defp shorten_url(url) do
    url
    |> URI.parse()
    |> shorten_parts(url)
  end

  defp shorten_parts(%URI{host: host, path: path}, url) when is_binary(host) do
    segments = String.split(path || "", "/", trim: true)
    shorten_segments(host, segments, url)
  end

  defp shorten_parts(_uri, url), do: url

  defp shorten_segments(host, [], _url), do: host
  defp shorten_segments(host, [only], _url), do: "#{host}/#{only}"
  defp shorten_segments(host, segments, _url), do: "#{host}/…/#{List.last(segments)}"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, schema: @schema, elsewhere: @elsewhere)

    ~H"""
    <div>
      <div class="card">
        <header>
          Triggers
          <button :if={!@editing} class="btn small primary" phx-click="new" phx-target={@myself}>Add trigger</button>
        </header>
        <table :if={@triggers != []} class="list stack">
          <thead>
            <tr>
              <th>Name</th><th>Schedule</th><th>Next run</th><th>Last run</th><th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={{trigger, index} <- Enum.with_index(@triggers || [])}>
              <td class="lead">
                <b>{trigger["name"]}</b>
                <div :if={trigger["prompt"] || trigger["prompt_file"]} class="sub">
                  {trigger["prompt"] || "reads #{trigger["prompt_file"]}"}
                </div>
              </td>
              <td data-label="Schedule" class="schedule">
                <span class="tag">{kind(trigger)}</span>
                <code class="clip" title={when_text(trigger, @agent)}>{short_when(trigger, @agent)}</code>
              </td>
              <td data-label="Next run" class="when">
                {next_run(trigger, @next_runs[trigger["name"]], @paused[trigger["name"]])}
              </td>
              <td data-label="Last run">
                <.last_run
                  last={@last_runs[trigger["name"]]}
                  open={@open}
                  runs={@started_by.(trigger["name"])}
                />
              </td>
              <td class="num">
                <button
                  type="button"
                  class="btn small row-menu-button"
                  popovertarget={"trigger-menu-#{index}"}
                  style={"anchor-name: --trigger-menu-#{index}"}
                  aria-label={"Actions for #{trigger["name"]}"}
                  title="Actions"
                >
                  <svg
                    viewBox="0 0 24 24"
                    width="16"
                    height="16"
                    fill="currentColor"
                    aria-hidden="true"
                  >
                    <circle cx="5" cy="12" r="2" /><circle cx="12" cy="12" r="2" /><circle
                      cx="19"
                      cy="12"
                      r="2"
                    />
                  </svg>
                </button>
                <nav
                  id={"trigger-menu-#{index}"}
                  class="row-menu"
                  style={"position-anchor: --trigger-menu-#{index}"}
                  popover
                  aria-label={"Actions for #{trigger["name"]}"}
                >
                  <button
                    type="button"
                    popovertarget={"trigger-menu-#{index}"}
                    popovertargetaction="hide"
                    phx-click="edit"
                    phx-value-name={trigger["name"]}
                    phx-target={@myself}
                  >Edit</button>
                  <button
                    type="button"
                    popovertarget={"trigger-menu-#{index}"}
                    popovertargetaction="hide"
                    phx-click={if @paused[trigger["name"]], do: "resume", else: "pause"}
                    phx-value-name={trigger["name"]}
                    phx-target={@myself}
                  >{if @paused[trigger["name"]], do: "Resume", else: "Pause"}</button>
                  <button
                    type="button"
                    class="danger"
                    popovertarget={"trigger-menu-#{index}"}
                    popovertargetaction="hide"
                    phx-click="remove"
                    phx-value-name={trigger["name"]}
                    phx-target={@myself}
                    data-confirm={"Remove #{trigger["name"]}?"}
                  >Remove</button>
                </nav>
              </td>
            </tr>
          </tbody>
        </table>
        <div :if={@triggers == [] and !@editing} class="empty">
          No triggers. The agent runs only when it receives a message.
        </div>
      </div>

      <form
        :if={@editing}
        id="trigger-form"
        class="card"
        phx-change="change"
        phx-submit="save"
        phx-target={@myself}
      >
        <header>
          {if @editing == :new, do: "New trigger", else: "Edit #{@editing}"}
          <span class="actions">
            <button type="button" class="btn small" phx-click="cancel" phx-target={@myself}>Cancel</button>
            <button class="btn small primary">Save</button>
          </span>
        </header>
        <div class="body">
          <p class="sub" style="margin-top: 0">
            Set <code>every</code>
            for a schedule, <code>at</code>
            for one run, <code>feed</code>
            for RSS or Atom feeds, or <code>webhook</code> for incoming requests.
          </p>
          <Form.fields
            schema={@schema}
            params={@params}
            only={
              ~w(trigger prompt every at timezone feed webhook prompt_file ask_in history overlap missed
                 jitter max_failures)
            }
            except={@elsewhere}
            target={@myself}
          />
        </div>
      </form>
    </div>
    """
  end

  attr :last, :map, default: nil, doc: "The trigger's last run, and how many failed in a row."
  attr :open, :any, required: true
  attr :runs, :string, required: true, doc: "The path of the trigger's runs."

  defp last_run(assigns) do
    ~H"""
    <span :if={!@last} class="sub">None yet</span>
    <div :if={@last}>
      <.link patch={@open.(@last["run"])} class="when" title={@last["run"]["started_at"]}>
        {ago(@last["run"]["started_at"])}
      </.link>
      <.status value={@last["run"]["status"]} />
      <div class="sub">
        <span :if={@last["failing"] > 1} class="bad">{@last["failing"]} failed in a row · </span>
        <.link patch={@runs}>All its runs</.link>
      </div>
    </div>
    """
  end
end
