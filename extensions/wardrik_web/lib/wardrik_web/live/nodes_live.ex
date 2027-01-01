defmodule WardrikWeb.NodesLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components
  import WardrikWeb.SectionCard

  alias WardrikA2UI.Series
  alias WardrikWeb.Chart
  alias WardrikWeb.PageChat

  @prompts [
    "Is any node under strain?",
    "Which agents use the most memory, and why?"
  ]

  @described 10

  @every 5_000
  # Five minutes of samples, one every five seconds.
  @kept 60

  @system_paths ["/dev/", "/proc/", "/run/", "/sys/", "/."]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@every, :refresh)

    {:ok,
     socket
     |> assign(page_title: "Nodes", nodes: [], asleep: 0, states: nil, runtime: nil, history: %{})
     |> assign(agents: [], last: %{}, rates: %{}, error: nil, runtime_error: nil)
     |> assign(:shown_names, %{})
     |> load()
     |> PageChat.attach(&describe_chat/1)}
  end

  @impl true
  def handle_event("reload", _params, socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "deployment.reload", %{}) do
      {:ok, %{"problems" => [_problem | _others] = problems}} ->
        {:noreply,
         load(put_flash(socket, :error, Enum.map_join(problems, " ", &"The deployment #{&1}")))}

      {:ok, _answer} ->
        {:noreply, load(put_flash(socket, :info, "Reloaded agent definitions."))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, load(socket)}

  defp load(socket), do: runtime(nodes(socket))

  defp nodes(socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "deployment.nodes", %{}) do
      {:ok, %{"nodes" => nodes, "asleep" => asleep} = answer} ->
        assign(socket, nodes: nodes, asleep: asleep, states: states(answer), error: nil)

      {:error, error} ->
        assign(socket, error: error.message)
    end
  end

  # Older servers don't have deployment.runtime. The page then shows only the node list.
  defp runtime(socket) do
    with %{} <- WardrikProtocol.operation("deployment.runtime"),
         {:ok, runtime} <- Wardrik.Scope.run(socket.assigns.scope, "deployment.runtime", %{}) do
      socket
      |> assign(runtime: runtime, runtime_error: nil)
      |> assign(history: record(socket.assigns.history, runtime["nodes"]))
      |> rates(runtime["agents"])
      |> name_new_agents()
    else
      nil -> socket
      {:error, error} -> assign(socket, runtime_error: error.message)
    end
  end

  defp name_new_agents(%{assigns: %{agents: agents, shown_names: shown}} = socket) do
    unnamed =
      agents
      |> Enum.map(& &1["agent"])
      |> Enum.uniq()
      |> Enum.reject(&is_map_key(shown, &1))

    assign(socket, :shown_names, look_up(shown, unnamed, socket.assigns.names))
  end

  defp look_up(shown, [], _names), do: shown

  defp look_up(shown, unnamed, names) do
    unnamed
    |> Map.new(&{&1, &1})
    |> Map.merge(names.(unnamed))
    |> Map.merge(shown)
  end

  # Older servers count only the agents on each node.
  defp states(%{"running" => running, "idle" => idle, "parked" => parked}),
    do: %{running: running, idle: idle, parked: parked}

  defp states(_answer), do: nil

  defp record(history, nodes) do
    at = System.system_time(:millisecond)

    Map.new(nodes, fn node ->
      sample = %{
        at: at,
        cpu: node["scheduler_utilization"],
        memory: node["memory"]["total"],
        run_queue: node["run_queue"],
        processes: node["processes"]["count"]
      }

      {node["name"], Enum.take([sample | Map.get(history, node["name"], [])], @kept)}
    end)
  end

  # Reductions per second, from the change since the last sample.
  defp rates(socket, agents) do
    now = System.monotonic_time(:millisecond)

    rates =
      for agent <- agents,
          key = {agent["agent"], agent["conversation"]},
          {at, before} <- [socket.assigns.last[key]],
          now > at,
          into: %{},
          do: {key, max(agent["reductions"] - before, 0) * 1000 / (now - at)}

    last = Map.new(agents, &{{&1["agent"], &1["conversation"]}, {now, &1["reductions"]}})
    assign(socket, agents: agents, rates: rates, last: last)
  end

  defp list_points(history, name, read) do
    history
    |> Map.get(name, [])
    |> Enum.map(&{&1.at, read.(&1)})
    |> Enum.reverse()
  end

  defp read_percent(sample), do: Float.round(sample.cpu * 100.0, 1)
  defp read_megabytes(sample), do: Float.round(sample.memory / 1024 ** 2, 1)

  # Mounts of the same disk report the same size and use, so show it once, at its shortest path.
  defp disks(node) do
    (node["os"]["disks"] || [])
    |> Enum.reject(&small_system_mount?/1)
    |> Enum.sort_by(&String.length(&1["path"]))
    |> Enum.uniq_by(&{&1["total_bytes"], &1["used_percent"]})
    |> Enum.sort_by(& &1["used_percent"], :desc)
  end

  defp small_system_mount?(%{"path" => path, "total_bytes" => total}),
    do: total < 1024 ** 3 and String.starts_with?(path <> "/", @system_paths)

  defp describe_chat(%{assigns: assigns}) do
    [
      "The person is writing from the dashboard's Nodes page. It shows the nodes in the cluster, their resource use, and the agents that use the most memory. It refreshes every 5 seconds.",
      describe_states(assigns.states, assigns.asleep),
      describe_nodes(assigns.runtime, assigns.nodes),
      describe_agents(assigns.agents, assigns.rates, assigns.shown_names)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp describe_states(nil, asleep), do: "#{asleep} agents are asleep."

  defp describe_states(states, asleep),
    do:
      "#{states.running} agents are working, #{states.idle} are idle, #{states.parked} wait on a person, and #{asleep} are asleep."

  defp describe_nodes(nil, nodes) do
    nodes
    |> Enum.map(&"- #{&1["name"]}: #{&1["agents"]} agents")
    |> PageChat.describe_list("The nodes:")
  end

  defp describe_nodes(runtime, _nodes) do
    runtime["nodes"]
    |> Enum.map(&describe_node/1)
    |> PageChat.describe_list("The nodes:")
  end

  defp describe_node(node) do
    "- #{node["name"]}: #{node["agents"]} agents, up #{took(node["uptime_ms"])}, CPU #{cpu(node["scheduler_utilization"])}, run queue #{node["run_queue"]}, memory #{bytes(node["memory"]["total"])}, #{number(node["processes"]["count"])} processes" <>
      describe_disks(disks(node))
  end

  defp describe_disks([]), do: ""

  defp describe_disks(disks) do
    disks
    |> Enum.map_join(", ", &"#{&1["path"]} #{&1["used_percent"]}% used")
    |> then(&", disks: #{&1}")
  end

  defp describe_agents([], _rates, _names), do: nil

  defp describe_agents(agents, rates, names) do
    agents
    |> Enum.take(@described)
    |> Enum.map(&describe_agent(&1, rates, names[&1["agent"]]))
    |> PageChat.describe_list("The agents that use the most memory:")
  end

  defp describe_agent(agent, rates, name) do
    rate = rate(rates[{agent["agent"], agent["conversation"]}])

    "- #{name} (#{agent["agent"]}) in #{agent["title"] || agent["conversation"] || "no conversation"} on #{agent["node"]}: memory #{bytes(agent["memory_bytes"])}, mailbox #{number(agent["message_queue"])}, work per second #{rate}"
  end

  defp cpu(value), do: "#{round(value * 100)}%"

  defp rate(nil), do: "—"
  defp rate(per_second), do: number(round(per_second))

  @memory [
    {"processes", "Processes", "Memory of every process on the node, agents included."},
    {"code", "Code", "Loaded modules. A release loads all of its code when it starts."},
    {"binary", "Binaries",
     "Large binaries that processes share, such as HTTP bodies and model replies."},
    {"persistent_term", "Persistent terms",
     "Data that libraries load once and read often, such as the catalog of LLM models."},
    {"ets", "ETS tables", "In-memory tables that the deployment and its libraries keep."},
    {"atom", "Atoms", "The names that code uses. They stay for the life of the node."}
  ]

  @limits [
    {"processes", "Processes"},
    {"ports", "Ports"},
    {"atoms", "Atoms"},
    {"ets_tables", "ETS tables"}
  ]

  # Applications listed before "more applications".
  @applications_shown 8
  @disks_shown 3

  # The memory the listed types don't cover: the runtime's own allocators, ports and the rest.
  defp other(memory) do
    listed = Enum.sum_by(@memory, fn {type, _label, _tip} -> memory[type] || 0 end)
    max(memory["total"] - listed, 0)
  end

  # Process groups by application, the busiest first.
  defp list_applications(node) do
    (node["process_groups"] || [])
    |> Enum.group_by(& &1["application"])
    |> Enum.map(fn {application, modules} ->
      %{
        name: application || "No application",
        processes: Enum.sum_by(modules, & &1["processes"]),
        memory: Enum.sum_by(modules, & &1["memory_bytes"]),
        modules: modules
      }
    end)
    |> Enum.sort_by(&{-&1.processes, &1.name})
  end

  defp memory_tip(memory) do
    beam =
      "Memory the BEAM has allocated for its own data. On an idle node, most of it is loaded code and data that libraries keep."

    if memory["resident"],
      do:
        beam <>
          " The OS counts #{bytes(memory["resident"])}, because the BEAM keeps freed memory for reuse.",
      else: beam
  end

  attr :id, :string, required: true, doc: "The start of each section's ID."
  attr :apps, :list, required: true

  defp applications(assigns) do
    ~H"""
    <.section
      :for={app <- @apps}
      id={"#{@id}-#{app.name}"}
      label={app.name}
      count={app.processes}
      about={bytes(app.memory)}
    >
      <.section_table id={"#{@id}-#{app.name}-modules"} rows={app.modules} even>
        <:col :let={module} label="Module"><code>{module["module"]}</code></:col>
        <:col :let={module} label="Processes" numeric>{number(module["processes"])}</:col>
        <:col :let={module} label="Memory" numeric>{bytes(module["memory_bytes"])}</:col>
      </.section_table>
    </.section>
    """
  end

  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :detail, :string, required: true, doc: "What the number counts, under it."

  defp tile(assigns) do
    ~H"""
    <div class="tile">
      <span class="tile-label">{@label}</span>
      <span class="tile-value">{number(@value)}</span>
      <span class="tile-sub">{@detail}</span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :value, :string, required: true, doc: "The newest value, beside the title."
  attr :least, :integer, default: 0, doc: "The lowest value at the top of the chart."
  attr :detail, :string, default: nil, doc: "A second number, before the value."
  attr :unit, :string, required: true
  attr :points, :list, required: true, doc: "The last 5 minutes as `{time, value}`, oldest first."
  attr :tip, :string, required: true

  defp trend(assigns) do
    ~H"""
    <.section_card id={@id} title={@title} class="tips">
      <:facts>
        <span :if={@detail}>{@detail}</span>
        <span><b>{@value}</b><.tip text={@tip} /></span>
      </:facts>
      <Chart.chart
        id={@id <> "-chart"}
        variant="area"
        unit={@unit}
        least={@least}
        series={[%Series{label: @title, points: @points}]}
        label={@title <> " over the last 5 minutes"}
      />
    </.section_card>
    """
  end

  attr :disk, :map, required: true

  defp disk(assigns) do
    ~H"""
    <.meter
      label={"Disk " <> @disk["path"]}
      count={div(@disk["total_bytes"] * @disk["used_percent"], 100)}
      limit={@disk["total_bytes"]}
      format={&bytes/1}
    />
    """
  end

  defp write_load(os),
    do: Enum.map_join(["load_1", "load_5", "load_15"], ", ", &Float.round(os[&1] / 1, 2))

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        memory_types: @memory,
        limits: @limits,
        applications_shown: @applications_shown,
        disks_shown: @disks_shown,
        prompts: @prompts
      )

    ~H"""
    <.head
      title="Nodes"
      lead="The nodes in the cluster, their resource use, and the agents that use the most memory. This page refreshes every 5 seconds. The charts are in UTC."
    >
      <:actions>
        <button
          class="btn"
          phx-click="reload"
          data-confirm="Reload all agent definitions? If the configuration changed too, the deployment restarts."
        >Reload definitions</button>
      </:actions>
    </.head>
    <div :if={@error} class="flash error">{@error}</div>
    <div class="tiles">
      <.tile label="Nodes" value={length(@nodes)} detail="In the cluster" />
      <.tile
        :if={!@states}
        label="Running"
        value={Enum.sum_by(@nodes, & &1["agents"])}
        detail="Agents in memory"
      />
      <.tile
        :if={@states}
        label="Working"
        value={@states.running}
        detail="Agents answering or running a tool"
      />
      <.tile
        :if={@states}
        label="Idle"
        value={@states.idle}
        detail="Agents in memory, using no CPU"
      />
      <.tile
        :if={@states}
        label="Waiting on a person"
        value={@states.parked}
        detail="Agents with a call to approve"
      />
      <.tile label="Asleep" value={@asleep} detail="Agents in the store, using no memory" />
    </div>

    <div :if={@runtime_error} class="flash info">
      Resource use isn't available: {@runtime_error}
    </div>

    <.section_card :if={!@runtime} id="nodes" title="Nodes">
      <.section_table id="node-rows" rows={@nodes}>
        <:col :let={node} label="Node"><code>{node["name"]}</code></:col>
        <:col :let={node} label="Agents" numeric>{number(node["agents"])}</:col>
      </.section_table>
    </.section_card>

    <section
      :for={node <- (@runtime && @runtime["nodes"]) || []}
      class="node"
      id={"node-" <> node["name"]}
    >
      <header class="node-head">
        <h2>{node["name"]}</h2>
        <p>
          Up {took(node["uptime_ms"])} · OTP {node["otp_release"]} · Elixir {node["elixir_version"]}
        </p>
      </header>

      <div class="node-trends">
        <.trend
          id={"cpu-" <> node["name"]}
          title="Scheduler use"
          value={cpu(node["scheduler_utilization"])}
          unit="%"
          least={100}
          points={list_points(@history, node["name"], &read_percent/1)}
          tip="How busy the BEAM's schedulers were over the last 250 ms. An idle node stays near 0%."
        />
        <.trend
          id={"memory-" <> node["name"]}
          title="BEAM memory"
          value={bytes(node["memory"]["total"])}
          detail={node["memory"]["resident"] && "#{bytes(node["memory"]["resident"])} in the OS"}
          unit="MB"
          points={list_points(@history, node["name"], &read_megabytes/1)}
          tip={memory_tip(node["memory"])}
        />
        <.trend
          id={"queue-" <> node["name"]}
          title="Run queue"
          value={number(node["run_queue"])}
          unit="waiting"
          least={4}
          points={list_points(@history, node["name"], & &1.run_queue)}
          tip="Processes ready to run that wait for a scheduler. 0 means the node keeps up with its work."
        />
        <.trend
          id={"processes-" <> node["name"]}
          title="Processes"
          value={number(node["processes"]["count"])}
          unit="processes"
          points={list_points(@history, node["name"], & &1.processes)}
          tip="BEAM processes are light, a few KB each. Most belong to the web server and libraries. What runs on this node lists them."
        />
      </div>

      <div class="node-use">
        <.section_card id={"memory-types-" <> node["name"]} title="Memory by type" class="tips">
          <div class="meters">
            <.meter
              :for={{type, label, tip} <- @memory_types}
              :if={node["memory"][type]}
              label={label}
              tip={tip}
              count={node["memory"][type]}
              limit={node["memory"]["total"]}
              format={&bytes/1}
              warn={false}
            />
            <.meter
              label="Other"
              tip="The runtime's own memory: allocators, ports, schedulers and the rest."
              count={other(node["memory"])}
              limit={node["memory"]["total"]}
              format={&bytes/1}
              warn={false}
            />
          </div>
        </.section_card>

        <.section_card id={"limits-" <> node["name"]} title="Limits" class="tips">
          <:facts>
            <span>The BEAM's fixed limits<.tip text="How close the node is to the BEAM's fixed limits. A bar turns red at 80%." /></span>
          </:facts>
          <div class="meters">
            <.meter
              :for={{key, label} <- @limits}
              label={label}
              count={node[key]["count"]}
              limit={node[key]["limit"]}
            />
          </div>
        </.section_card>

        <.section_card :if={node["os"]} id={"machine-" <> node["name"]} title="Machine" class="tips">
          <:facts>
            <span><b>{node["logical_processors"] || "—"}</b> cores</span>
            <span><b>{node["schedulers_online"]}</b> of {node["schedulers"]} schedulers online</span>
          </:facts>
          <div class="meters">
            <.meter
              :if={node["os"]["memory_total_bytes"] && node["os"]["memory_available_bytes"]}
              label="Memory"
              tip="Memory in use by everything on the machine, not only this node."
              count={node["os"]["memory_total_bytes"] - node["os"]["memory_available_bytes"]}
              limit={node["os"]["memory_total_bytes"]}
              format={&bytes/1}
            />
            <.disk :for={disk <- Enum.take(disks(node), @disks_shown)} disk={disk} />
            <div class="meter-text">
              <span>Load over 1, 5 and 15 minutes</span>
              <span class="num">{write_load(node["os"])}</span>
            </div>
          </div>
          <.section
            :if={length(disks(node)) > @disks_shown}
            id={"more-disks-" <> node["name"]}
            label="More disks"
            count={length(disks(node)) - @disks_shown}
          >
            <div class="meters">
              <.disk :for={disk <- Enum.drop(disks(node), @disks_shown)} disk={disk} />
            </div>
          </.section>
        </.section_card>
      </div>

      <.section_card id={"apps-" <> node["name"]} title="What runs on this node" class="tips">
        <:facts>
          <span>Processes by application<.tip text="Processes grouped by the application whose code they run. Each running agent adds one process, and one more for each turn or tool call in progress. Sleeping agents add none." /></span>
        </:facts>
        <.applications
          id={"app-" <> node["name"]}
          apps={Enum.take(list_applications(node), @applications_shown)}
        />
        <.section
          :if={length(list_applications(node)) > @applications_shown}
          id={"more-apps-" <> node["name"]}
          label="More applications"
          count={length(list_applications(node)) - @applications_shown}
        >
          <.applications
            id={"app-" <> node["name"]}
            apps={Enum.drop(list_applications(node), @applications_shown)}
          />
        </.section>
      </.section_card>
    </section>

    <.section_card :if={@runtime} id="agents" title="Agents by memory">
      <.section_table :if={@agents != []} id="agent-rows" rows={@agents}>
        <:col :let={agent} label="Agent">
          <.link
            class="section-name"
            title={agent["agent"]}
            navigate={
              WardrikWeb.path(@dashboard, ["agents", agent["agent"]], %{
                "conversation" => agent["conversation"]
              })
            }
          >
            {Map.get(@shown_names, agent["agent"], agent["agent"])}
          </.link>
          <small :if={agent["conversation"]} title={agent["conversation"]}>
            {agent["title"] || agent["conversation"]}
          </small>
        </:col>
        <:col :let={agent} label="Node"><code>{agent["node"]}</code></:col>
        <:col :let={agent} label="Memory" numeric>{bytes(agent["memory_bytes"])}</:col>
        <:col :let={agent} label="Binaries" numeric>{bytes(agent["binary_bytes"])}</:col>
        <:col :let={agent} label="Mailbox" numeric>{number(agent["message_queue"])}</:col>
        <:col :let={agent} label="Processes" numeric>{number(agent["processes"])}</:col>
        <:col
          :let={agent}
          label="Work per second"
          numeric
          title={fn _agent -> "BEAM reductions per second" end}
        >
          {rate(@rates[{agent["agent"], agent["conversation"]}])}
        </:col>
      </.section_table>
      <.section_empty :if={@agents == []}>No agents are running.</.section_empty>
    </.section_card>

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
      hint="The assistant sees these nodes and agents. Ask it what the numbers mean."
    />
    """
  end
end
