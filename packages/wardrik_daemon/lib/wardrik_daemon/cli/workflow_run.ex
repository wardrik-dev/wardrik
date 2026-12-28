defmodule WardrikDaemon.CLI.WorkflowRun do
  @moduledoc """
  Prints a workflow run as `workflow view` and `workflow watch` show it, and a workflow's stats.

  `print/2` shows each job with its status and duration, each step under it, and the end of the
  log of each step that failed. `watch/2` prints a line each time a job or step starts or ends,
  from the run's stream, until the run ends.
  """

  alias WardrikDaemon.CLI.Clock
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table
  alias WardrikDaemon.Client

  @ended ~w(success failure cancelled skipped)
  @log_lines 20
  @quiet 60_000

  @doc "Prints `run`: its header, then each job and its steps."
  @spec print(Context.t(), map()) :: :ok
  def print(cx, run) do
    Context.puts(cx, say_header(run))
    Enum.each(run["jobs"], &print_job(cx, &1, "  "))
  end

  defp say_header(run) do
    [
      Owl.Data.tag(run["id"], :bright),
      "  #{run["workflow"]}  ",
      tag_status(run["status"]),
      Owl.Data.tag(
        "  started #{Clock.ago(run["started_at"])} by #{say_starter(run)}#{say_total(run)}",
        :light_black
      )
    ]
  end

  @doc "Says what started the run: its webhook, its schedule, or whom it acts for."
  @spec say_starter(map()) :: String.t()
  def say_starter(%{"trigger" => "webhook"}), do: "webhook"
  def say_starter(%{"trigger" => "schedule-" <> _number}), do: "schedule"
  def say_starter(run), do: run["principal"]

  defp say_total(%{"finished_at" => nil}), do: ""
  defp say_total(run), do: ", took #{say_took(run)}"

  defp print_job(cx, job, indent) do
    Context.puts(cx, [indent, mark(job["status"]), " ", job["name"] || job["id"], say_job(job)])
    Enum.each(job["steps"], &print_step(cx, &1, indent <> "    "))
    Enum.each(job["instances"] || [], &print_job(cx, &1, indent <> "    "))
    print_error(cx, job["error"], indent <> "    ")
  end

  defp say_job(%{"status" => "skipped"}), do: Owl.Data.tag("  skipped", :light_black)

  defp say_job(job),
    do: join_facts([say_matrix(job["matrix"]), say_attempt(job["attempt"]), say_took(job)])

  defp join_facts(facts) do
    case Enum.reject(facts, &(&1 in ["", "—"])) do
      [] -> ""
      kept -> Owl.Data.tag(["  ", Enum.intersperse(kept, ", ")], :light_black)
    end
  end

  defp say_matrix(nil), do: ""

  defp say_matrix(matrix),
    do: Enum.map_join(matrix, " ", fn {key, value} -> "#{key}=#{value}" end)

  defp say_attempt(attempt) when attempt > 1, do: "attempt #{attempt}"
  defp say_attempt(_attempt), do: ""

  defp print_step(cx, step, indent) do
    facts = join_facts([say_took(step), say_usage(step["usage"])])
    Context.puts(cx, [indent, mark(step["conclusion"]), " ", step["name"], facts])
    print_log(cx, step, indent <> "    ")
  end

  defp print_log(cx, %{"outcome" => "failure", "log" => log}, indent) when log != "" do
    log
    |> String.split("\n", trim: true)
    |> Enum.take(-@log_lines)
    |> Enum.each(&Context.puts(cx, Owl.Data.tag(indent <> &1, :light_black)))
  end

  defp print_log(_cx, _step, _indent), do: :ok

  defp print_error(_cx, nil, _indent), do: :ok
  defp print_error(cx, error, indent), do: Context.puts(cx, Owl.Data.tag(indent <> error, :red))

  defp say_usage(nil), do: ""

  defp say_usage(usage),
    do:
      "#{Clock.amount(usage["input_tokens"] + usage["output_tokens"])} tokens, #{say_usd(usage["micro_usd"])}"

  defp say_usd(micro), do: "$" <> :erlang.float_to_binary(micro / 1.0e6, decimals: 4)

  defp mark("success"), do: Owl.Data.tag("✔", :green)
  defp mark("failure"), do: Owl.Data.tag("✖", :red)
  defp mark("running"), do: Owl.Data.tag("●", :cyan)
  defp mark("cancelled"), do: Owl.Data.tag("■", :yellow)
  defp mark("skipped"), do: Owl.Data.tag("–", :light_black)
  defp mark(_waiting), do: Owl.Data.tag("○", :light_black)

  defp tag_status("success"), do: Owl.Data.tag("success", :green)
  defp tag_status("failure"), do: Owl.Data.tag("failure", :red)
  defp tag_status("running"), do: Owl.Data.tag("running", :cyan)
  defp tag_status(status), do: Owl.Data.tag(status, :yellow)

  @doc "Returns how long a run, job or step took, such as `850 ms`, `4.2s` or `3m 10s`, or `—` while it runs."
  @spec say_took(map()) :: String.t()
  def say_took(%{"started_at" => started, "finished_at" => finished})
      when is_binary(started) and is_binary(finished) do
    {:ok, from, _offset} = DateTime.from_iso8601(started)
    {:ok, to, _offset} = DateTime.from_iso8601(finished)

    to
    |> DateTime.diff(from, :millisecond)
    |> say_ms()
  end

  def say_took(_running), do: "—"

  defp say_ms(ms) when ms < 1000, do: "#{ms} ms"
  defp say_ms(ms) when ms < 60_000, do: "#{Float.round(ms / 1000, 1)}s"
  defp say_ms(ms), do: "#{div(ms, 60_000)}m #{div(rem(ms, 60_000), 1000)}s"

  @doc """
  Follows `run` until it ends, printing a line each time a job or step starts or ends. Returns
  `:ok` when the run succeeds, and the reason otherwise, so the command exits with status 1.
  """
  @spec watch(Context.t(), map()) :: :ok | {:error, String.t()}
  def watch(cx, %{"status" => "running"} = run) do
    input = %{"owner" => run["owner"], "run" => run["id"]}

    with {:ok, client} <- Context.client(cx),
         {:ok, stream} <- open(client, input) do
      Context.puts(cx, say_header(run))
      follow(cx, stream, %{})
    end
  end

  def watch(cx, run) do
    Context.show(cx, run, &print(cx, &1))
    conclude(run)
  end

  defp open(client, input) do
    case Client.open(client, "workflow_runs.get", input) do
      {:ok, stream} -> {:ok, stream}
      {:error, _type, message} -> {:error, message}
    end
  end

  defp follow(cx, stream, seen) do
    case Client.next(stream, @quiet) do
      {:ok, runs, stream} -> take_runs(cx, stream, runs, seen)
      :timeout -> follow(cx, stream, seen)
      _closed -> {:error, "The daemon closed the stream before the run ended."}
    end
  end

  defp take_runs(cx, stream, [], seen), do: follow(cx, stream, seen)

  defp take_runs(cx, stream, [run | later], seen) do
    seen = announce(cx, run, seen)

    if run["status"] == "running" do
      take_runs(cx, stream, later, seen)
    else
      Client.close(stream)
      finish(cx, run)
    end
  end

  defp finish(cx, run) do
    Context.show(cx, run, fn run ->
      Context.puts(cx, [
        "Run ",
        run["id"],
        " ",
        tag_status(run["status"]),
        " after ",
        say_took(run),
        "."
      ])
    end)

    conclude(run)
  end

  defp conclude(%{"status" => "success"}), do: :ok
  defp conclude(%{"id" => id, "status" => status}), do: {:error, "Run #{id} ended: #{status}."}

  defp announce(%{json?: true}, _run, seen), do: seen

  defp announce(cx, run, seen) do
    run["jobs"]
    |> Enum.flat_map(&list_parts/1)
    |> Enum.reduce(seen, &announce_part(cx, &1, &2))
  end

  defp list_parts(job) do
    name = job["name"] || job["id"]
    key = {job["id"], job["matrix"], job["attempt"]}
    own = [{key, name <> say_again(job["attempt"]), job}]

    steps =
      for step <- job["steps"],
          do: {{key, step["id"]}, "#{name} › #{step["name"]}", step}

    instances = Enum.flat_map(job["instances"] || [], &list_instance(&1, name))
    own ++ steps ++ instances
  end

  defp say_again(attempt) when attempt > 1, do: " (attempt #{attempt})"
  defp say_again(_attempt), do: ""

  defp list_instance(instance, name) do
    label = "#{name} (#{say_matrix(instance["matrix"])})"
    list_parts(Map.put(instance, "name", label))
  end

  defp announce_part(cx, {key, label, part}, seen) do
    status = part["status"] || part["conclusion"]

    if Map.get(seen, key) == status or status == "waiting" do
      seen
    else
      Context.puts(cx, say_change(label, status, part))
      print_log(cx, part, "    ")
      Map.put(seen, key, status)
    end
  end

  defp say_change(label, "running", _part), do: [mark("running"), " ", label, " started"]

  defp say_change(label, status, part) when status in @ended,
    do: [
      mark(status),
      " ",
      label,
      " ",
      status,
      Owl.Data.tag("  " <> say_took(part), :light_black)
    ]

  defp say_change(label, status, _part), do: [mark(status), " ", label, " ", status]

  @doc "Prints a workflow's stats as a table: a row for each job, and one for each of its steps."
  @spec print_stats(Context.t(), map()) :: :ok
  def print_stats(cx, %{"runs" => 0, "workflow" => name}),
    do: Context.puts(cx, "#{name} has no ended runs yet.")

  def print_stats(cx, stats) do
    Context.puts(
      cx,
      "The last #{stats["runs"]} runs: #{say_share(stats)} succeeded, median #{say_spread(stats, "p50")}."
    )

    rows = Enum.flat_map(stats["jobs"], &stats_rows/1)

    Table.print(cx,
      header: [
        "JOB AND STEP",
        "RUNS",
        "SUCCEEDED",
        "MEDIAN",
        "P95",
        "SENT BACK",
        "TOKENS/RUN",
        "COST/RUN"
      ],
      rows: rows,
      empty: "No jobs."
    )
  end

  defp stats_rows(job) do
    row = [
      job["name"],
      "#{job["runs"]}",
      say_share(job),
      say_spread(job, "p50"),
      say_spread(job, "p95"),
      say_sent_back(job["sent_back"]),
      "",
      ""
    ]

    [row | Enum.map(job["steps"], &stats_step/1)]
  end

  defp stats_step(step) do
    [
      "  " <> step["name"],
      "#{step["runs"]}",
      say_share(step),
      say_spread(step, "p50"),
      say_spread(step, "p95"),
      "",
      say_tokens(step["usage"], step["runs"]),
      say_cost(step["usage"], step["runs"])
    ]
  end

  defp say_tokens(%{} = usage, runs) when runs > 0 do
    tokens = usage["input_tokens"] + usage["output_tokens"]

    tokens
    |> div(runs)
    |> Clock.amount()
  end

  defp say_tokens(_usage, _runs), do: "—"

  defp say_cost(%{} = usage, runs) when runs > 0, do: say_usd(div(usage["micro_usd"], runs))
  defp say_cost(_usage, _runs), do: "—"

  defp say_share(%{"runs" => 0}), do: "—"
  defp say_share(%{"runs" => runs, "success" => success}), do: "#{round(success * 100 / runs)}%"

  defp say_spread(%{"duration_ms" => %{} = spread}, key), do: say_ms(spread[key])
  defp say_spread(_none, _key), do: "—"

  defp say_sent_back(0), do: "—"
  defp say_sent_back(count), do: "#{count}"
end
