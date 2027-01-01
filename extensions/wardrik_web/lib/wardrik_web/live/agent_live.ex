defmodule WardrikWeb.AgentLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias Phoenix.LiveView.JS
  alias WardrikWeb.AgentTabs
  alias WardrikWeb.Dashboard
  alias WardrikWeb.Follow
  alias WardrikWeb.Now
  alias WardrikWeb.Timeline
  alias WardrikWeb.WaitingCall

  @in_runs ~w(wardrik.run. wardrik.tool_call. wardrik.step. wardrik.message.started
              wardrik.message.completed wardrik.message.retrying)

  @page 100

  @impl true
  def mount(%{"agent" => agent}, _session, socket) do
    names = socket.assigns.names.([agent])
    name = Map.get(names, agent, agent)

    socket =
      socket
      |> assign(
        page_title: name,
        name: name,
        agent: agent
      )
      |> assign(tab: nil, file: nil, read: nil, now: nil, followed_input: nil)
      |> assign(data: nil, error: nil, shown_names: %{})
      |> assign(run_id: nil, run: nil, trigger: nil, listed: nil, cursors: [])
      |> Timeline.init()
      |> assign(runtime: nil, runtime_at: nil, work: nil)
      |> assign(:nodes, nodes(socket.assigns.scope))
      |> assign(:source, read_source(socket.assigns.scope, agent))

    if connected?(socket), do: :timer.send_interval(5_000, :refresh)
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = open_conversation(socket, params["conversation"])

    tab =
      if params["tab"] in Enum.map(socket.assigns.tabs, &elem(&1, 0)),
        do: params["tab"],
        else: choose_tab(socket.assigns.conversation)

    socket =
      socket
      |> assign(tab: tab, file: params["file"], run_id: params["run"], trigger: params["trigger"])
      |> open_list({socket.assigns.conversation, tab, params["trigger"]})
      |> Timeline.forget_shown()
      |> load()

    {:noreply, follow(socket)}
  end

  defp open_list(%{assigns: %{listed: list}} = socket, list), do: socket
  defp open_list(socket, list), do: assign(socket, listed: list, cursors: [])

  defp open_conversation(%{assigns: %{agent: agent}} = socket, conversation) do
    input =
      Map.reject(
        %{"agent" => agent, "conversation" => conversation},
        &is_nil(elem(&1, 1))
      )

    socket
    |> assign(conversation: conversation, input: input, tabs: AgentTabs.list(conversation))
    |> runtime()
  end

  defp follow(%{assigns: %{input: input, followed_input: input}} = socket), do: socket

  defp follow(%{assigns: %{input: input, now: now}} = socket) do
    socket
    |> assign(:followed_input, input)
    |> Now.follow(input, now["cursor"])
  end

  @impl true
  def handle_event(event, params, socket) when event in ~w(ask approve deny older),
    do: {:noreply, Timeline.handle_event(event, params, socket)}

  def handle_event("page-older", %{"cursor" => cursor}, socket) do
    socket =
      socket
      |> update(:cursors, &[cursor | &1])
      |> load()

    {:noreply, socket}
  end

  def handle_event("page-newer", _params, socket) do
    socket =
      socket
      |> update(:cursors, &Enum.drop(&1, 1))
      |> load()

    {:noreply, socket}
  end

  def handle_event("decide", params, socket) do
    socket =
      socket
      |> WaitingCall.decide(params)
      |> load()

    {:noreply, socket}
  end

  def handle_event("move", %{"node" => node}, socket) when node != "",
    do: {:noreply, act(socket, "agent.move", %{"node" => node}, "Moving to #{node}.")}

  def handle_event("move", _params, socket), do: {:noreply, socket}

  def handle_event("forget", _params, socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "agent.forget", %{
           "agent" => socket.assigns.agent
         }) do
      {:ok, _answer} ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{socket.assigns.name}.")
         |> push_navigate(to: WardrikWeb.path(socket.assigns.dashboard, []))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  def handle_event("kill", %{"call" => call}, socket),
    do: {:noreply, act(socket, "agent.kill", %{"call" => call}, "Stopped the tool call.")}

  def handle_event(action, _params, socket) when action in ~w(cancel stop clear spawn) do
    done = %{
      "cancel" => "Cancelled.",
      "stop" => "Stopped.",
      "clear" => "Cleared.",
      "spawn" => "Started."
    }

    {:noreply, act(socket, "agent." <> action, %{}, done[action])}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, runtime(socket)}

  def handle_info({WardrikWeb.Components, :flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  def handle_info({Follow, _message} = message, socket),
    do: {:noreply, Follow.handle(message, socket, &load/1, on_event: &add_draft/2)}

  # The agent's page follows all the conversations, and its timeline shows only the main one.
  defp add_draft(%{"conversation" => _other}, %{assigns: %{conversation: nil}} = socket),
    do: socket

  defp add_draft(event, socket), do: Timeline.add_draft(event, socket)

  defp act(socket, id, input, done), do: Timeline.act(socket, id, input, done, &load/1)

  defp load(socket) do
    scope = socket.assigns.scope

    input = put_trigger(socket.assigns.input, socket.assigns.tab, socket.assigns.trigger)

    with {:ok, read} <- Wardrik.Scope.run(scope, "agent.read", socket.assigns.input),
         {:ok, now} <- Now.read(scope, read, socket.assigns.input),
         {:ok, data} <- read_tab(socket.assigns, input) do
      socket
      |> assign(read: read, now: now, error: nil)
      |> put_data(data)
    else
      {:error, error} -> assign(socket, error: error.message)
    end
  end

  defp put_trigger(input, "runs", trigger) when is_binary(trigger),
    do: Map.put(input, "trigger", trigger)

  defp put_trigger(input, _tab, _trigger), do: input

  defp put_data(%{assigns: %{tab: "timeline"}} = socket, timeline) do
    socket
    |> assign(:data, %{})
    |> Timeline.put_timeline(timeline)
  end

  defp put_data(%{assigns: %{tab: "runs", run_id: id}} = socket, data) when is_binary(id) do
    socket
    |> assign(:data, data)
    |> assign(:run, read_run(socket.assigns, id))
  end

  defp put_data(%{assigns: %{tab: "access", names: names}} = socket, data) do
    shown =
      data["workspaces"]
      |> Map.keys()
      |> names.()

    assign(socket, data: data, run: nil, shown_names: shown)
  end

  defp put_data(%{assigns: %{tab: "waiting", names: names}} = socket, data) do
    shown =
      data["waiting"]
      |> Enum.map(& &1["asked"])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> names.()

    assign(socket, data: data, run: nil, shown_names: shown)
  end

  defp put_data(socket, data), do: assign(socket, data: data, run: nil)

  defp read_run(%{scope: scope, input: input}, id) do
    item = "run-" <> id
    page = Map.merge(input, %{"through" => item, "limit" => 1})

    case Wardrik.Scope.run(scope, "agent.timeline", page) do
      {:ok, %{"items" => [%{"id" => ^item} = run]}} -> run
      _none -> nil
    end
  end

  # Older servers don't have agent.runtime. A sleeping agent has no runtime.
  defp read_source(scope, agent) do
    case Wardrik.Scope.run(scope, "agent.definition", %{"agent" => agent}) do
      {:ok, answer} -> answer["source"]
      {:error, _error} -> nil
    end
  end

  defp runtime(socket) do
    with %{} <- WardrikProtocol.operation("agent.runtime"),
         {:ok, runtime} <-
           Wardrik.Scope.run(socket.assigns.scope, "agent.runtime", socket.assigns.input) do
      now = System.monotonic_time(:millisecond)
      assign(socket, runtime: runtime, runtime_at: now, work: work(socket.assigns, runtime, now))
    else
      _none -> assign(socket, runtime: nil, work: nil)
    end
  end

  defp work(
         %{runtime: %{"reductions" => before}, runtime_at: at},
         %{"reductions" => now_count},
         now
       ),
       do: max(now_count - before, 0) * 1000 / max(now - at, 1)

  defp work(_assigns, _runtime, _now), do: nil

  defp read_tab(%{tab: "events", scope: scope, cursors: cursors}, input),
    do: Now.list_events(scope, input, cursors)

  defp read_tab(%{tab: "runs", scope: scope, cursors: cursors}, input) do
    with {:ok, %{"runs" => runs} = data} <- tab(scope, "runs", input) do
      {page, older} = take_runs(runs, cursors)
      {:ok, Map.merge(data, %{"page" => page, "older" => older})}
    end
  end

  defp read_tab(%{tab: "conversations", scope: scope, cursors: cursors}, %{"agent" => agent}) do
    input = put_after(%{"agent" => agent, "limit" => @page}, cursors)

    with {:ok, data} <- Wardrik.Scope.run(scope, "conversations.list", input),
         do: {:ok, Map.put(data, "older", data["next"])}
  end

  defp read_tab(%{tab: tab, scope: scope}, input), do: tab(scope, tab, input)

  defp put_after(input, []), do: input
  defp put_after(input, [cursor | _newer]), do: Map.put(input, "after", cursor)

  defp take_runs(runs, cursors) do
    {page, rest} =
      runs
      |> skip_runs(cursors)
      |> Enum.split(@page)

    {page, if(rest != [], do: List.last(page)["id"])}
  end

  defp skip_runs(runs, []), do: runs

  defp skip_runs(runs, [last | _newer]) do
    runs
    |> Enum.drop_while(&(&1["id"] != last))
    |> Enum.drop(1)
  end

  defp tab(scope, "timeline", input),
    do: Wardrik.Scope.run(scope, "agent.timeline", Timeline.limit_to_page(input))

  defp tab(scope, "runs", %{"conversation" => _one} = input),
    do: Wardrik.Scope.run(scope, "agent.runs", input)

  defp tab(scope, "runs", input),
    do: Wardrik.Scope.run(scope, "agent.runs", Map.put(input, "all_conversations", true))

  defp tab(scope, "calls", input), do: Wardrik.Scope.run(scope, "agent.calls", input)

  defp tab(scope, "waiting", %{"agent" => agent} = input) do
    with {:ok, %{"interrupts" => waiting}} <-
           Wardrik.Scope.run(scope, "interrupts.list", %{"agents" => [agent]}),
         do: {:ok, %{"waiting" => Enum.filter(waiting, &in_conversation?(&1, input))}}
  end

  # These tabs' components load what they show themselves.
  defp tab(_scope, tab, _input) when tab in ["definition", "files", "knowledge", "triggers"],
    do: {:ok, nil}

  defp tab(scope, "access", input),
    do: Wardrik.Scope.run(scope, "agent.resolved", Map.take(input, ["agent"]))

  defp in_conversation?(waiting, %{"conversation" => conversation}),
    do: waiting["conversation"] == conversation

  defp in_conversation?(_waiting, _input), do: true

  # Show Move only when there's another node and the scope can list nodes.
  defp nodes(scope) do
    case Wardrik.Scope.run(scope, "deployment.nodes", %{}) do
      {:ok, %{"nodes" => nodes}} -> Enum.map(nodes, & &1["name"])
      {:error, _error} -> []
    end
  end

  @doc """
  The agent's tabs other than its timeline, each as a label and the path to it, for a chat to link
  to. A chat's conversation keeps the runs and calls to that chat.
  """
  @spec links(WardrikWeb.Dashboard.t(), String.t(), String.t() | nil) :: [
          {String.t(), String.t()}
        ]
  def links(dashboard, agent, conversation) do
    conversation
    |> AgentTabs.list()
    |> List.keydelete("timeline", 0)
    |> Enum.map(fn {tab, label} -> {label, tab_path(dashboard, agent, conversation, tab)} end)
  end

  defp choose_tab(nil), do: "runs"
  defp choose_tab(_conversation), do: "timeline"

  defp run_path(dashboard, agent, run, trigger),
    do:
      WardrikWeb.path(dashboard, ["agents", agent], %{
        "conversation" => run["conversation"],
        "tab" => "runs",
        "trigger" => trigger,
        "run" => run["id"]
      })

  defp trigger_path(dashboard, agent, trigger),
    do: WardrikWeb.path(dashboard, ["agents", agent], %{"tab" => "runs", "trigger" => trigger})

  defp event_run_path(dashboard, agent, %{"type" => type} = event) do
    with true <- String.starts_with?(type, @in_runs),
         "00-" <> <<run::binary-32, "-", _rest::binary>> <- event["traceparent"] do
      run_path(dashboard, agent, %{"id" => run, "conversation" => event["conversation"]}, nil)
    else
      _none -> nil
    end
  end

  defp conversation_path(dashboard, agent, conversation, tab),
    do:
      WardrikWeb.path(dashboard, ["agents", agent], %{
        "conversation" => conversation,
        "tab" => tab
      })

  defp tab_path(dashboard, agent, conversation, tab),
    do:
      WardrikWeb.path(dashboard, ["agents", agent], %{
        "conversation" => conversation,
        "tab" => if(tab == choose_tab(conversation), do: nil, else: tab)
      })

  defp source_files(agent) do
    %{
      of: %{"agent" => agent},
      list: "agent.files",
      read: "agent.file",
      search: "agent.memory_search",
      put: "agent.file_put",
      delete: "agent.file_delete",
      about: "The agent keeps its notes, drafts and skills here. Pick a file to read it."
    }
  end

  defp link_files(dashboard, agent),
    do: &WardrikWeb.path(dashboard, ["agents", agent], %{"tab" => "files", "file" => &1})

  @impl true
  def render(assigns) do
    ~H"""
    <.head title={@name} lead={@conversation && "Conversation #{@conversation}"}>
      <:badge :if={@now}><.status value={@now["status"]} /></:badge>
      <:crumb><.link navigate={WardrikWeb.path(@dashboard, [])}>Agents</.link> /</:crumb>
      <:actions>
        <.live live={@live} stopped={@stopped} />
        <button :if={@read && @read["status"] == "running"} class="btn" phx-click="cancel">Cancel run</button>
        <button :if={@read && @read["status"] in ["asleep", "crashed"]} class="btn" phx-click="spawn">Start</button>
        <button
          :if={@read && @read["status"] not in ["asleep", "unreadable", "crashed"]}
          class="btn"
          phx-click="stop"
        >Stop</button>
        <button
          class="btn danger"
          phx-click="clear"
          data-confirm="Clear this agent's history? This can't be undone."
        >Clear history</button>
        <button
          :if={!@conversation && @source != "config"}
          class="btn danger"
          phx-click="forget"
          data-confirm={"Delete #{@name}? Its definition, history and triggers are deleted. This can't be undone."}
        >Delete</button>
      </:actions>
    </.head>

    <div :if={@error} class="flash error">{@error}</div>

    <nav class="tabs sticky" aria-label="Agent">
      <.link :for={{label, path} <- Dashboard.tabs(@dashboard, :agent, assigns)} href={path}>{label}</.link>
      <.link
        :for={{tab, label} <- @tabs}
        patch={tab_path(@dashboard, @agent, @conversation, tab)}
        class={tab == @tab && "on"}
      >{label}</.link>
    </nav>

    <.live_component
      :if={@tab == "files"}
      module={WardrikWeb.FilesComponent}
      id="files"
      scope={@scope}
      source={source_files(@agent)}
      path={@file}
      link={link_files(@dashboard, @agent)}
    />

    <div :if={@tab != "files"} class="layout">
      <div>
        <Timeline.timeline
          :if={@tab == "timeline" && @data}
          items={@streams.items}
          more={@more}
          timezone={@timezone}
        />
        <.live_component :if={@tab == "timeline"} module={WardrikWeb.Drafts} id="drafts" />
        <Timeline.composer :if={@tab == "timeline"} />
        <.runs
          :if={@tab == "runs" && @data}
          timezone={@timezone}
          runs={@data["runs"]}
          page={@data["page"]}
          older={@data["older"]}
          cursors={@cursors}
          totals={@data["totals"]}
          run={@run}
          run_id={@run_id}
          open={&run_path(@dashboard, @agent, &1, @trigger)}
          started_by={&trigger_path(@dashboard, @agent, &1)}
          trigger={@trigger}
          everything={tab_path(@dashboard, @agent, @conversation, "runs")}
          converse={&conversation_path(@dashboard, @agent, &1, nil)}
          all={!@conversation}
        />
        <.conversations
          :if={@tab == "conversations" && @data}
          conversations={@data["conversations"]}
          older={@data["older"]}
          cursors={@cursors}
          path={&conversation_path(@dashboard, @agent, &1, &2)}
        />
        <div :if={@tab == "waiting" && @data} class="waiting-calls">
          <div :if={@data["waiting"] == []} class="card empty">
            Nothing waits on a person.
          </div>
          <WaitingCall.card
            :for={waiting <- @data["waiting"]}
            :key={{waiting["conversation"], waiting["interrupt"]["id"]}}
            waiting={waiting}
            dashboard={@dashboard}
            agent={false}
            names={@shown_names}
          />
        </div>
        <.calls
          :if={@tab == "calls" && @data}
          calls={@data["calls"]}
          open={&run_path(@dashboard, @agent, %{"id" => &1, "conversation" => @conversation}, nil)}
        />
        <.live_component
          :if={@tab == "knowledge"}
          module={WardrikWeb.KnowledgeComponent}
          id="knowledge"
          scope={@scope}
          agent={@agent}
          file_path={link_files(@dashboard, @agent)}
          knowledge_path={&link_knowledge(@dashboard, &1, &2)}
        />
        <.live_component
          :if={@tab == "definition"}
          module={WardrikWeb.DefinitionComponent}
          id="definition"
          scope={@scope}
          agent={@agent}
          name={@name}
          dashboard={@dashboard}
          list_models={@models}
        />
        <.live_component
          :if={@tab == "triggers"}
          module={WardrikWeb.TriggersComponent}
          id="triggers"
          scope={@scope}
          agent={@agent}
          open={&run_path(@dashboard, @agent, &1, nil)}
          started_by={&trigger_path(@dashboard, @agent, &1)}
        />
        <div :if={@tab == "events" && @data} id="agent-page">
          <.events
            timezone={@timezone}
            events={@data["events"]}
            open={&event_run_path(@dashboard, @agent, &1)}
            converse={!@conversation && (&conversation_path(@dashboard, @agent, &1, nil))}
          />
          <.pager older={@data["older"]} cursors={@cursors} />
        </div>
        <.access
          :if={@tab == "access" && @data}
          access={@data}
          dashboard={@dashboard}
          names={@shown_names}
        />
      </div>

      <aside>
        <div :if={@now} class="card">
          <header>Now</header>
          <div class="body">
            <dl class="facts">
              <dt>Status</dt><dd><.status value={@now["status"]} /></dd>
              <%= if @now["status"] == "unreadable" do %>
                <dt>Problem</dt><dd>{@now["problem"]}. Define it again to start it over.</dd>
              <% end %>
              <%= if @now["status"] == "crashed" do %>
                <dt>Problem</dt><dd>{@now["problem"]}</dd>
              <% end %>
              <dt>Queued</dt><dd>{@now["pending"]}</dd>
              <dt>Node</dt>
              <dd class="mono">
                <.page_link to={
                  @now["node"] && @nodes != [] && WardrikWeb.path(@dashboard, ["nodes"])
                }>
                  {@now["node"] || "—"}
                </.page_link>
              </dd>
              <dt>Next run</dt><dd>{ago(@now["next_run"])}</dd>
              <dt>Spent today</dt><dd>{usd(get_in(@now, ["spent_today", "usd"]))}</dd>
              <dt>Tokens today</dt><dd>{number(get_in(@now, ["spent_today", "tokens"]) || 0)}</dd>
              <%= if @runtime do %>
                <dt>Memory</dt><dd title="Memory of the agent's processes">
                  {bytes(@runtime["memory_bytes"])}
                </dd>
                <dt>Mailbox</dt><dd title="Messages waiting in the agent's mailbox">
                  {number(@runtime["message_queue"])}
                </dd>
                <dt>Processes</dt><dd title="The agent, its turn and its running tool calls">
                  {@runtime["processes"]}
                </dd>
                <dt>Work</dt><dd title="BEAM reductions per second">
                  {if @work, do: "#{number(round(@work))}/s", else: "—"}
                </dd>
              <% end %>
            </dl>
            <.doing
              :if={@now["activity"]}
              activity={@now["activity"]}
              busy={@now["busy"]}
              path={&conversation_path(@dashboard, @agent, &1, &2)}
            />
            <form
              :if={length(@nodes) > 1 and !@conversation}
              id="move-form"
              class="move"
              phx-submit="move"
            >
              <select name="node" aria-label="Move to node">
                <option value="">Move to…</option>
                <option :for={node <- @nodes} :if={node != @read["node"]} value={node}>{node}</option>
              </select>
              <button class="btn small">Move</button>
            </form>
          </div>
        </div>
        <.panels
          dashboard={@dashboard}
          slot={:agent}
          scope={@scope}
          assigns={%{agent: @agent, conversation: @conversation, read: @read}}
        />
      </aside>
    </div>
    """
  end

  attr :older, :string, required: true, doc: "The cursor of the next page back, or `nil`."
  attr :cursors, :list, required: true, doc: "The cursors of the pages that the reader opened."

  defp pager(assigns) do
    ~H"""
    <div :if={@cursors != [] or @older} class="pager">
      <button :if={@cursors != []} class="btn" phx-click={turn_page("page-newer", %{})}>
        Show newer
      </button>
      <button :if={@older} class="btn" phx-click={turn_page("page-older", %{"cursor" => @older})}>
        Show older
      </button>
    </div>
    """
  end

  defp turn_page(event, value) do
    event
    |> JS.push(value: value)
    |> JS.focus_first(to: "#agent-page")
  end

  attr :activity, :map, required: true
  attr :busy, :list, required: true, doc: "The other conversations that run or wait."
  attr :path, :any, required: true, doc: "Returns a conversation's path, given it and a tab."

  defp doing(assigns) do
    ~H"""
    <div class="doing">
      <div class="label">Doing</div>
      <ul>
        <li :if={(@activity["doing"] || []) == [] and @busy == []} class="sub">
          Idle since {ago(@activity["since"])}
        </li>
        <li :for={item <- @activity["doing"] || []} title={item["type"]}>
          {doing_text(item)}
          <span :if={item["since"] || @activity["since"]} class="sub">
            · {ago(item["since"] || @activity["since"])}
          </span>
        </li>
        <li :for={entry <- @busy} :key={entry["id"]}>
          <.link navigate={@path.(entry["id"], open_tab(entry))} title={entry["id"]}>
            {entry["title"] || "Private conversation"}
          </.link>
          <.status value={entry["status"]} />
        </li>
      </ul>
    </div>
    """
  end

  attr :runs, :list, required: true, doc: "All the runs, for the chart."
  attr :page, :list, required: true, doc: "The runs that the table shows."
  attr :older, :string, required: true, doc: "The cursor of the next page back, or `nil`."
  attr :cursors, :list, required: true, doc: "The cursors of the pages that the reader opened."
  attr :totals, :map, required: true
  attr :run, :map, default: nil, doc: "The open run's timeline item."
  attr :run_id, :string, default: nil
  attr :open, :any, required: true, doc: "Returns the path that opens a run."
  attr :converse, :any, required: true, doc: "Returns the path of a conversation's timeline."
  attr :all, :boolean, default: false, doc: "Whether the runs are of all the conversations."
  attr :started_by, :any, required: true, doc: "Returns the path of a trigger's runs."
  attr :trigger, :string, default: nil, doc: "The trigger whose runs these are, if only its."
  attr :everything, :string, required: true, doc: "The path of all the runs."
  attr :timezone, :string, required: true, doc: "The deployment's time zone."

  defp runs(assigns) do
    days = count_days(assigns.runs, Date.utc_today())
    assigns = assign(assigns, days: days, week: Enum.take(days, -7))

    ~H"""
    <div :if={@trigger} class="card">
      <header>
        Runs that {@trigger} started
        <.link patch={@everything} class="btn small">Show all runs</.link>
      </header>
    </div>
    <div class="stats">
      <div class="stat">
        <b>{micro_usd(@totals["cost_micro_usd"])}</b><span>spent</span>
      </div>
      <div class="stat">
        <b>{number(@totals["runs"])}</b>
        <span>runs<span :if={@totals["failed"] > 0} class="bad"> · {@totals["failed"]} failed</span></span>
      </div>
      <div class="stat"><b>{number(@totals["tool_calls"])}</b><span>tool calls</span></div>
      <div class="stat">
        <b title={"#{number(@totals["input_tokens"])} in, #{number(@totals["output_tokens"])} out"}>
          {tokens(@totals["input_tokens"] + @totals["output_tokens"])}
        </b>
        <span>tokens</span>
      </div>
      <div class="stat">
        <b title={write_full(@totals["last_at"], @timezone)}>{ago(@totals["last_at"])}</b><span>last run</span>
      </div>
    </div>
    <div :if={@runs != []} class="card" id="trend">
      <header>The last 30 days</header>
      <div class="body">
        <dl class="facts">
          <dt>Runs</dt>
          <dd>
            <.spark values={Enum.map(@days, & &1.runs)} label="Runs per day" />
            <span class="sub">{number(Enum.sum_by(@week, & &1.runs))} in the last 7 days</span>
          </dd>
          <dt>Failed</dt>
          <dd>
            <.spark values={Enum.map(@days, & &1.failed)} label="Failed runs per day" />
            <span class="sub">{number(Enum.sum_by(@week, & &1.failed))} in the last 7 days</span>
          </dd>
          <dt>Spent</dt>
          <dd>
            <.spark
              values={Enum.map(@days, & &1.cost)}
              label="Spent per day"
              format={&micro_usd/1}
            />
            <span class="sub">{micro_usd(Enum.sum_by(@week, & &1.cost))} in the last 7 days</span>
          </dd>
        </dl>
      </div>
    </div>
    <div class="card" id="agent-page">
      <table class="list stack">
        <thead>
          <tr>
            <th>Started</th>
            <th :if={@all}>Conversation</th>
            <th>Status</th>
            <th class="num">Tool calls</th>
            <th class="num">Tokens</th>
            <th class="num">Cost</th>
            <th class="num">Took</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={run <- @page} :key={run["id"]} class={run["id"] == @run_id && "on"}>
            <td class="lead" title={write_full(run["started_at"], @timezone)}>
              <.link patch={@open.(run)} class="when">{ago(run["started_at"])}</.link>
              <div class="sub">
                <code :if={run["model"]}>{run["model"]}</code>
                <span :if={run["source"]}> · from {run["source"]}</span>
                <span :for={trigger <- run["triggers"] || []}>
                  · by <.link patch={@started_by.(trigger)}>{trigger}</.link>
                </span>
              </div>
            </td>
            <td :if={@all} data-label="Conversation">
              <.link :if={run["conversation"]} navigate={@converse.(run["conversation"])} class="mono">
                {run["conversation"]}
              </.link>
              <span :if={!run["conversation"]} class="sub">its own</span>
            </td>
            <td data-label="Status">
              <.status value={run["status"]} />
              <div :if={run["error"]} class="sub bad">{run["error"]}</div>
            </td>
            <td class="num" data-label="Tool calls">
              {number(run["tool_calls"])}
              <div :if={run["tool_errors"] > 0} class="sub bad">{run["tool_errors"]} failed</div>
            </td>
            <td
              class="num"
              data-label="Tokens"
              title={"#{number(run["input_tokens"])} in, #{number(run["output_tokens"])} out"}
            >
              {tokens(run["input_tokens"] + run["output_tokens"])}
              <div class="sub">
                {tokens(run["input_tokens"])} in · {tokens(run["output_tokens"])} out
              </div>
            </td>
            <td class="num" data-label="Cost">{micro_usd(run["cost_micro_usd"])}</td>
            <td
              class="num"
              data-label="Took"
              title={run["duration_ms"] && "#{number(run["duration_ms"])} ms"}
            >
              {took(run["duration_ms"])}
            </td>
          </tr>
        </tbody>
      </table>
      <div :if={@runs == []} class="empty">No runs yet.</div>
    </div>
    <.pager older={@older} cursors={@cursors} />
    <div :if={@run} class="timeline" id="run">
      <Timeline.item id={@run["id"]} item={@run} chat={false} />
    </div>
    <div :if={@run_id && !@run} class="card empty" id="run">
      This run is no longer in the conversation.
    </div>
    """
  end

  attr :conversations, :list, required: true
  attr :older, :string, required: true, doc: "The cursor of the next page back, or `nil`."
  attr :cursors, :list, required: true, doc: "The cursors of the pages that the reader opened."
  attr :path, :any, required: true, doc: "Returns a conversation's path, given it and a tab."

  defp conversations(assigns) do
    ~H"""
    <div class="card" id="agent-page">
      <table class="list stack">
        <thead>
          <tr>
            <th>Conversation</th><th>Status</th><th class="num">Waiting</th><th>Last message</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={entry <- @conversations} :key={entry["id"]}>
            <td class="lead">
              <.link navigate={@path.(entry["id"], open_tab(entry))} title={entry["id"]}>
                {entry["title"] || "Private conversation"}
              </.link>
            </td>
            <td data-label="Status"><.status value={entry["status"]} /></td>
            <td class="num" data-label="Waiting">{entry["waiting"]}</td>
            <td class="sub" data-label="Last message">{ago(entry["last_message_at"])}</td>
            <td class="num">
              <.link navigate={@path.(entry["id"], "runs")}>Runs</.link>
            </td>
          </tr>
        </tbody>
      </table>
      <div :if={@conversations == []} class="empty">
        No conversations. Everything it does is in its own history.
      </div>
    </div>
    <.pager older={@older} cursors={@cursors} />
    """
  end

  attr :access, :map, required: true
  attr :dashboard, :any, required: true
  attr :names, :map, required: true

  defp access(assigns) do
    ~H"""
    <p class="note">
      What your app gives this agent. Your app decides this each time the agent runs.
    </p>

    <div class="card">
      <header>Works for</header>
      <div class="body">
        <code :if={@access["principal"]}>{@access["principal"]["id"]}</code>
        <span :if={!@access["principal"]}>No one. The agent has no credentials.</span>
      </div>
    </div>

    <div class="card">
      <header>MCP servers</header>
      <table :if={@access["servers"] != []} class="list stack">
        <thead>
          <tr>
            <th>Name</th><th>Server</th><th>Tools</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={server <- @access["servers"]}>
            <td class="lead">
              <.page_link to={setting_path(@dashboard, :servers, %{"owner" => server["owner"]})}>
                <code>{server["name"]}</code>
              </.page_link>
              <div :if={server["owner"]} class="sub">{server["owner"]}</div>
            </td>
            <td data-label="Server" class="mono">{server["server"]}</td>
            <td data-label="Tools">
              <span
                :if={server["tools"] == []}
                class="pill failed"
                title="The server is down or hasn't listed its tools yet."
              >
                no tools now
              </span>
              <details :if={server["tools"] != []}>
                <summary>{length(server["tools"])} tools</summary>
                <ul class="plain">
                  <li :for={tool <- server["tools"]} class="mono">{tool}</li>
                </ul>
              </details>
            </td>
          </tr>
        </tbody>
      </table>
      <div :if={@access["servers"] == []} class="empty">No MCP servers.</div>
    </div>

    <div class="card">
      <header>Policies</header>
      <div class="body">
        <p :if={rules(@access["policy"]) == []} class="sub">
          Your app sets no policy for this agent.
        </p>
        <.json :for={policy <- rules(@access["policy"])} value={policy} />
        <details :for={{name, policy} <- Enum.sort(@access["policies"])} class="group">
          <summary>
            Named policy
            <.page_link to={setting_path(@dashboard, :policies, %{"policy" => name})}>
              <code>{name}</code>
            </.page_link>
          </summary>
          <.json value={policy} />
        </details>
      </div>
    </div>

    <div class="card">
      <header>
        Notify targets
        <.page_link to={setting_path(@dashboard, :notify_targets, %{})} class="btn small">
          Manage
        </.page_link>
      </header>
      <table :if={@access["notify"] != []} class="list">
        <tbody>
          <tr :for={target <- @access["notify"]}>
            <td class="lead"><code>{target["name"]}</code></td>
            <td>{target["target"] || "Sent by your app"}</td>
          </tr>
        </tbody>
      </table>
      <div :if={@access["notify"] == []} class="empty">No notify targets.</div>
    </div>

    <div :if={@access["channels"] != %{} or @access["workspaces"] != %{}} class="card">
      <header>Channels and workspaces</header>
      <div class="body">
        <dl class="facts">
          <%= for {channel, workspace} <- Enum.sort(@access["channels"]) do %>
            <dt>Channel {channel}</dt><dd class="mono">{workspace}</dd>
          <% end %>
          <%= for {agent, mode} <- Enum.sort(@access["workspaces"]) do %>
            <dt>Workspace</dt>
            <dd>
              <.link navigate={WardrikWeb.path(@dashboard, ["agents", agent])} title={agent}>{Map.get(
                @names,
                agent,
                agent
              )}</.link>
              <span class="sub">{if mode == "write", do: "read and write", else: "read only"}</span>
            </dd>
          <% end %>
        </dl>
      </div>
    </div>

    <div :if={(@access["knowledge"] || []) != []} class="card">
      <header>Knowledge</header>
      <div class="body">
        <p class="sub">It reads the shared knowledge of:</p>
        <ul class="plain">
          <li :for={owner <- @access["knowledge"]}>
            <.page_link to={setting_path(@dashboard, :knowledge, %{"owner" => owner})}>
              <code>{owner}</code>
            </.page_link>
          </li>
        </ul>
      </div>
    </div>

    <div :if={@access["defaults"] != %{}} class="card">
      <header>Defaults</header>
      <div class="body"><.json value={@access["defaults"]} /></div>
    </div>
    """
  end

  # A policy with no rules encodes as %{}.
  defp rules(policies), do: Enum.reject(policies, &(&1 == %{}))

  attr :calls, :list, required: true
  attr :open, :any, required: true, doc: "Returns the path that opens a run, given its ID."

  defp calls(assigns) do
    ~H"""
    <div class="card">
      <table class="list">
        <thead>
          <tr>
            <th>Call</th><th>Tool</th><th>Run</th><th class="num">Running for</th><th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={call <- @calls} :key={call["id"]}>
            <td class="mono">{call["id"]}</td>
            <td class="mono">{call["name"]}</td>
            <td>
              <.link :if={call["run"]} patch={@open.(call["run"])}>Open its run</.link>
            </td>
            <td class="num">{Float.round(call["elapsed_ms"] / 1000, 1)}s</td>
            <td class="num">
              <button
                class="btn small danger"
                phx-click="kill"
                phx-value-call={call["id"]}
                data-confirm={"Stop #{call["name"]}? It stops at once, and the agent sees that it was stopped."}
              >Stop call</button>
            </td>
          </tr>
        </tbody>
      </table>
      <div :if={@calls == []} class="empty">No tool call is running.</div>
    </div>
    """
  end

  defp link_knowledge(dashboard, owner, nil),
    do: setting_path(dashboard, :knowledge, %{"owner" => owner})

  defp link_knowledge(dashboard, owner, file),
    do: setting_path(dashboard, :knowledge, %{"owner" => owner, "file" => file})

  defp setting_path(dashboard, key, query) do
    page = WardrikWeb.SettingPage.fetch!(key)
    if Map.has_key?(dashboard.settings, key), do: WardrikWeb.path(dashboard, [page.path], query)
  end

  attr :to, :any,
    required: true,
    doc: "The path to link to. Without one, it shows the content alone."

  attr :class, :string, default: nil
  slot :inner_block, required: true

  defp page_link(%{to: to} = assigns) when is_binary(to) do
    ~H"""
    <.link navigate={@to} class={@class}>{render_slot(@inner_block)}</.link>
    """
  end

  defp page_link(assigns) do
    ~H"""
    {render_slot(@inner_block)}
    """
  end

  defp count_days(runs, today) do
    by_day = Enum.group_by(runs, &find_day/1)

    for back <- 29..0//-1 do
      started = Map.get(by_day, Date.add(today, -back), [])

      %{
        runs: length(started),
        failed: Enum.count(started, &(&1["status"] == "failed")),
        cost: Enum.sum_by(started, &(&1["cost_micro_usd"] || 0))
      }
    end
  end

  defp find_day(run) do
    {:ok, started, _offset} = DateTime.from_iso8601(run["started_at"])
    DateTime.to_date(started)
  end

  defp open_tab(%{"title" => _title}), do: nil
  defp open_tab(_private), do: "runs"
end
