defmodule WardrikWeb.RunGraph do
  @moduledoc """
  Draws a workflow's jobs as a graph on the server, so it needs no JavaScript. `plan/1` draws the
  jobs of a workflow's definition, before any run. `graph/1` draws the jobs of one run, with each
  job's state.

  Each job is a box in a column. A job that needs no other job is in the first column, and every
  other job is one column to the right of the last job that it needs. An arrow joins each job to
  each job that it needs. A dashed arrow above the boxes joins a job with a send-back to the job
  that it can send work back to. Its label says how many times that job may run, and, once a run
  sends work back, how many times that job has run.

  In `plan/1`, each box shows the job's name, how many steps it has, and its `if` condition when
  the condition isn't the default, `success()`.

  In `graph/1`, each box shows the job's status, name and duration, and, given the workflow's stats,
  the job's median duration and how many of its runs succeeded. A running job shows the step that
  it is on, and an ended job shows how many steps it ran. A job with a matrix shows how many of its
  combinations have ended. A colored dot beside the name shows the status too. Pressing a box sends
  `"job"` with the job's `id`.

  Both graphs sit in a frame that scrolls. A graph wider than its frame starts zoomed out to fit
  it, but no further than its text stays readable. The buttons above the graph zoom in, zoom out and fit it again, Ctrl and the mouse wheel zoom
  too, and dragging the background scrolls the graph. The zoom is the reader's: it stays as it is
  while the run's jobs change.
  """

  use Phoenix.Component

  alias Phoenix.LiveView.JS

  alias WardrikWeb.RunStats

  @width 216
  @height 80
  @column 268
  @row 100
  @band 56
  @ended ~w(success failure cancelled skipped)

  attr :id, :string, default: "run-graph", doc: "The graph's id, unique on the page."
  attr :jobs, :list, required: true, doc: "The run's jobs from `workflow_runs.get`."
  attr :open, :string, default: nil, doc: "The ID of the job whose steps are shown."
  attr :now, DateTime, required: true, doc: "The time that a running job's duration runs to."

  attr :stats, :map,
    default: nil,
    doc: "The workflow's stats in the shape that `workflow_runs.stats` gives, or `nil`."

  @spec graph(map()) :: Phoenix.LiveView.Rendered.t()
  def graph(assigns) do
    assigns =
      assigns
      |> assign(:layout, lay_out(assigns.jobs))
      |> assign(:usual, index_stats(assigns.stats))

    ~H"""
    <.frame id={@id} label="The run's jobs" layout={@layout}>
      <.wires layout={@layout} arrow="run-graph-arrow" />
      <button
        :for={node <- @layout.nodes}
        type="button"
        class={["run-node", node.job["status"], node.job["id"] == @open && "open"]}
        style={"left: #{node.x}px; top: #{node.y}px"}
        phx-click="job"
        phx-value-id={node.job["id"]}
        aria-pressed={to_string(node.job["id"] == @open)}
      >
        <span class="name">
          <span class="dot" aria-hidden="true"></span>
          <span class="text">{node.job["name"] || node.job["id"]}</span>
        </span>
        <span class="facts">
          <span class="state" title={say_facts(node.job)}>{say_facts(node.job)}</span>
          <span>{last(node.job, @now)}</span>
        </span>
        <span class="usual">{RunStats.say_usual(@usual[node.job["id"]])}</span>
      </button>
    </.frame>
    """
  end

  attr :id, :string, default: "plan-graph", doc: "The graph's id, unique on the page."
  attr :jobs, :list, required: true, doc: "The workflow's jobs from `workflows.get`."

  @spec plan(map()) :: Phoenix.LiveView.Rendered.t()
  def plan(assigns) do
    assigns = assign(assigns, :layout, lay_out(assigns.jobs))

    ~H"""
    <.frame id={@id} label="The workflow's jobs" layout={@layout}>
      <.wires layout={@layout} arrow="plan-graph-arrow" />
      <div
        :for={node <- @layout.nodes}
        class="run-node plan"
        style={"left: #{node.x}px; top: #{node.y}px"}
      >
        <span class="name">
          <span class="text">{node.job["name"]}</span>
        </span>
        <span class="facts">
          <span>{count_steps(node.job["steps"])}</span>
        </span>
        <span class="usual" title={say_condition(node.job["if"])}>
          {say_condition(node.job["if"])}
        </span>
      </div>
    </.frame>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :layout, :map, required: true
  slot :inner_block, required: true

  defp frame(assigns) do
    ~H"""
    <div id={@id} class="run-graph" role="group" aria-label={@label} phx-hook="Zoom">
      <div class="graph-tools">
        <button type="button" class="btn small" data-zoom="out" aria-label="Zoom out">−</button>
        <button type="button" class="btn small" data-zoom="fit">Fit</button>
        <button type="button" class="btn small" data-zoom="in" aria-label="Zoom in">+</button>
      </div>
      <div class="graph-view">
        <div
          id={@id <> "-zoom"}
          class="graph-zoom"
          phx-mounted={JS.ignore_attributes(["style"])}
        >
          <div class="run-graph-plane" style={size(@layout)}>
            {render_slot(@inner_block)}
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :layout, :map, required: true
  attr :arrow, :string, required: true, doc: "The id of the arrowhead, unique on the page."

  defp wires(assigns) do
    ~H"""
    <svg width={@layout.width} height={@layout.height} aria-hidden="true">
      <defs>
        <marker
          id={@arrow}
          viewBox="0 0 8 8"
          refX="7"
          refY="4"
          markerWidth="8"
          markerHeight="8"
          orient="auto"
        >
          <path d="M0 0 L8 4 L0 8 z" />
        </marker>
      </defs>
      <path :for={edge <- @layout.edges} class="edge" d={edge} marker-end={"url(##{@arrow})"} />
      <g :for={back <- @layout.send_backs} class="send-back">
        <path d={back.path} marker-end={"url(##{@arrow})"} />
        <text x={back.x} y={back.y} text-anchor="middle">{back.label}</text>
      </g>
    </svg>
    """
  end

  defp count_steps([_one]), do: "1 step"
  defp count_steps(steps), do: "#{length(steps)} steps"

  defp say_condition("success()"), do: ""
  defp say_condition(condition), do: "if " <> condition

  defp index_stats(nil), do: %{}
  defp index_stats(%{"jobs" => jobs}), do: Map.new(jobs, &{&1["id"], &1})

  @doc "Returns the ID of the job to show first: the first that failed, else that runs, else the last."
  @spec choose([map()]) :: String.t() | nil
  def choose([]), do: nil

  def choose(jobs) do
    failed = Enum.find(jobs, &(&1["status"] == "failure"))
    running = Enum.find(jobs, &(&1["status"] == "running"))
    (failed || running || List.last(jobs))["id"]
  end

  @doc "Returns how long a job ran, or has run until `now`, such as `12s`, `4m 05s` or `1h 02m`."
  @spec last(map(), DateTime.t()) :: String.t()
  def last(%{"started_at" => nil}, _now), do: ""

  def last(%{"started_at" => started} = job, now) do
    ended = job["finished_at"]

    started
    |> seconds(ended, now)
    |> say_seconds()
  end

  defp seconds(started, ended, now) do
    started = read_time(started, now)

    ended
    |> read_time(now)
    |> DateTime.diff(started)
  end

  defp read_time(nil, now), do: now

  defp read_time(text, _now) do
    {:ok, time, _offset} = DateTime.from_iso8601(text)
    time
  end

  defp say_seconds(seconds) when seconds < 60, do: "#{max(seconds, 0)}s"

  defp say_seconds(seconds) when seconds < 3600,
    do: "#{div(seconds, 60)}m #{pad(rem(seconds, 60))}s"

  defp say_seconds(seconds), do: "#{div(seconds, 3600)}h #{pad(div(rem(seconds, 3600), 60))}m"

  defp pad(number) do
    number
    |> Integer.to_string()
    |> String.pad_leading(2, "0")
  end

  defp say_facts(%{"status" => status} = job) do
    case count(job) do
      "" -> status
      counted -> "#{status} · #{counted}"
    end
  end

  defp count(%{"status" => status}) when status in ["waiting", "skipped"], do: ""

  defp count(%{"instances" => instances}) when is_list(instances),
    do: "#{Enum.count(instances, &(&1["status"] in @ended))}/#{length(instances)} done"

  defp count(%{"status" => "running", "steps" => steps}) when is_list(steps),
    do: "step #{length(steps) + 1}"

  defp count(%{"steps" => steps}), do: count_steps(steps)

  @doc """
  Returns where each job's box goes, the arrows between the boxes, and the plane's size. The
  jobs come after the jobs that they need.
  """
  @spec lay_out([map()]) :: map()
  def lay_out(jobs) do
    columns = Enum.reduce(jobs, %{}, &place_column/2)
    band = if Enum.any?(jobs, & &1["send_back"]), do: @band, else: 0
    nodes = place_nodes(jobs, columns, band)
    at = Map.new(nodes, &{&1.job["id"], &1})

    %{
      nodes: nodes,
      edges: for(node <- nodes, need <- needs(node.job), do: draw_edge(at[need], node)),
      send_backs: for(node <- nodes, node.job["send_back"], do: draw_send_back(node, at)),
      width: measure_width(columns),
      height: measure_height(nodes, band)
    }
  end

  defp needs(job), do: job["needs"] || []

  defp measure_width(columns) do
    columns
    |> Map.values()
    |> Enum.max(fn -> 0 end)
    |> then(&((&1 + 1) * @column - (@column - @width)))
  end

  defp measure_height(nodes, band) do
    nodes
    |> Enum.map(&(div(&1.y - band, @row) + 1))
    |> Enum.max(fn -> 0 end)
    |> then(&(&1 * @row - (@row - @height) + band))
  end

  defp place_column(job, columns) do
    column =
      job
      |> needs()
      |> Enum.map(&(columns[&1] + 1))
      |> Enum.max(fn -> 0 end)

    Map.put(columns, job["id"], column)
  end

  defp place_nodes(jobs, columns, band) do
    jobs
    |> Enum.group_by(&columns[&1["id"]])
    |> Enum.flat_map(fn {column, in_column} ->
      in_column
      |> Enum.with_index()
      |> Enum.map(fn {job, row} -> %{job: job, x: column * @column, y: band + row * @row} end)
    end)
  end

  defp draw_edge(from, to) do
    {x1, y1} = {from.x + @width, from.y + div(@height, 2)}
    {x2, y2} = {to.x - 2, to.y + div(@height, 2)}
    middle = div(x1 + x2, 2)
    "M#{x1} #{y1} C#{middle} #{y1} #{middle} #{y2} #{x2} #{y2}"
  end

  defp draw_send_back(node, at) do
    %{"to" => to, "max_iterations" => max} = node.job["send_back"]
    target = at[to]
    {x1, x2} = {node.x + div(@width, 2), target.x + div(@width, 2)}

    %{
      path: "M#{x1} #{node.y} C#{x1} 14 #{x2} 14 #{x2} #{target.y - 2}",
      x: div(x1 + x2, 2),
      y: 16,
      label: say_send_back(target.job, node.job, max)
    }
  end

  defp say_send_back(
         %{"sent_back" => %{"from" => from, "iteration" => iteration}},
         %{"id" => from},
         max
       ),
       do: "sent back: run #{iteration} of #{max}"

  defp say_send_back(target, _sender, max),
    do: "sends back: #{target["name"]} runs up to #{max} times"

  defp size(layout), do: "width: #{layout.width}px; height: #{layout.height}px"
end
