defmodule WardrikDaemon.CLI.Workflows do
  @moduledoc false

  alias WardrikDaemon.CLI.Clock
  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table
  alias WardrikDaemon.CLI.WorkflowRun

  @group "Workflows"
  @owner [org: :string, user: :string]
  @owned "--org ORG or --user NAME reads another owner's, instead of the deployment's."

  @doc "Returns the commands on workflows and their runs."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "workflow ls",
        group: @group,
        switches: @owner,
        summary: "list the workflows, and how each one's last run ended",
        details: [@owned],
        run: &list/3
      },
      %Command{
        name: "workflow check",
        group: @group,
        arguments: "FILE",
        switches: @owner,
        count: 1,
        summary: "check the workflow in FILE without saving it",
        details: ["If workflow save would fail, prints why and exits with status 1."],
        run: &check/3
      },
      %Command{
        name: "workflow save",
        group: @group,
        arguments: "FILE",
        switches: @owner,
        count: 1,
        summary: "save the workflow in FILE, without a reload",
        details: [
          "The file name sets the workflow's name: fix-issue.yaml holds the workflow fix-issue.",
          "A workflow in workflows/ can't be replaced this way."
        ],
        run: &save/3
      },
      %Command{
        name: "workflow rm",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove a saved workflow",
        run: &remove/3
      },
      %Command{
        name: "workflow run",
        group: @group,
        arguments: "NAME",
        switches: @owner ++ [input: :keep, watch: :boolean],
        count: 1,
        summary: "start a run of a workflow",
        details: [
          "--input NAME=VALUE gives one of the workflow's inputs, and can be given again.",
          "--watch follows the run until it ends, as workflow watch does."
        ],
        run: &run/3
      },
      %Command{
        name: "workflow runs",
        group: @group,
        arguments: "NAME",
        switches: @owner ++ [limit: :integer],
        count: 1,
        summary: "list a workflow's runs, newest first",
        details: ["--limit sets how many to list, 20 by default."],
        run: &list_runs/3
      },
      %Command{
        name: "workflow view",
        group: @group,
        arguments: "RUN",
        switches: @owner,
        count: 1,
        summary: "show a run's jobs and steps, with the logs of the steps that failed",
        run: &view/3
      },
      %Command{
        name: "workflow watch",
        group: @group,
        arguments: "RUN",
        switches: @owner,
        count: 1,
        summary: "print each job and step of a run as it starts and ends, until the run ends",
        details: ["Exits with status 1 when the run doesn't succeed."],
        run: &watch/3
      },
      %Command{
        name: "workflow cancel",
        group: @group,
        arguments: "RUN",
        switches: @owner,
        count: 1,
        summary: "stop a run's jobs where they are",
        run: &cancel/3
      },
      %Command{
        name: "workflow rerun",
        group: @group,
        arguments: "RUN",
        switches: @owner ++ [job: :keep, watch: :boolean],
        count: 1,
        summary: "run the failed jobs of an ended run again",
        details: [
          "--job JOB runs that job again instead, and can be given again. The jobs that need",
          "it run again too. --watch follows the run until it ends."
        ],
        run: &rerun/3
      },
      %Command{
        name: "workflow stats",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "show how a workflow's last 50 runs went, job by job and step by step",
        run: &stats/3
      }
    ]
  end

  defp list([], flags, cx) do
    owner = Context.owner(cx, flags)

    with {:ok, %{"workflows" => workflows}} <-
           Context.call(cx, "workflows.list", %{"owner" => owner}) do
      rows = Enum.map(workflows, &list_row(cx, &1))

      Table.show(cx, %{"workflows" => workflows},
        header: ["WORKFLOW", "OWNER", "FROM", "LAST RUN"],
        rows: rows,
        empty: "No workflows. Write one in workflows/, or save one with workflow save."
      )
    end
  end

  defp list_row(cx, %{"owner" => owner, "name" => name, "source" => source}) do
    input = %{"owner" => owner, "name" => name, "limit" => 1}
    listed = Context.call(cx, "workflow_runs.list", input)
    [name, owner, source, say_last(listed)]
  end

  defp say_last({:ok, %{"runs" => [run | _older]}}),
    do: "#{run["status"]}, #{Clock.ago(run["started_at"])}"

  defp say_last(_none), do: "—"

  defp check([file], flags, cx) do
    with {:ok, input} <- read_input(cx, file, flags),
         {:ok, answer} <- Context.call(cx, "workflows.check", input) do
      Context.report_check(cx, answer, input["name"])
    end
  end

  defp save([file], flags, cx) do
    with {:ok, input} <- read_input(cx, file, flags),
         {:ok, answer} <- Context.call(cx, "workflows.put", input) do
      %{"name" => name, "owner" => owner} = input
      said = "Saved #{name} for #{owner}. Start it with `#{cx.program} workflow run #{name}`."
      Context.report_done(cx, answer, said)
    end
  end

  defp remove([name], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags), "name" => name}

    with {:ok, answer} <- Context.call(cx, "workflows.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end

  defp read_input(cx, file, flags) do
    with {:ok, workflow} <- read_workflow(file),
         do:
           {:ok,
            %{"owner" => Context.owner(cx, flags), "name" => name(file), "workflow" => workflow}}
  end

  defp read_workflow(file) do
    case YamlElixir.read_from_file(file) do
      {:ok, %{} = fields} -> {:ok, fields}
      {:ok, _other} -> {:error, "#{file} isn't a workflow: a workflow file is a YAML map."}
      {:error, error} -> {:error, "#{file} isn't YAML: #{Exception.message(error)}"}
    end
  end

  defp name(file) do
    file
    |> Path.basename()
    |> Path.rootname()
  end

  defp run([name], flags, cx) do
    with {:ok, pairs} <- Context.read_pairs(flags, :input) do
      input = %{"owner" => Context.owner(cx, flags), "name" => name, "inputs" => Map.new(pairs)}

      with {:ok, run} <- Context.call(cx, "workflows.run", input),
           do: follow_started(cx, run, flags, say_started(run))
    end
  end

  defp say_started(%{"status" => "pending", "id" => id, "group" => group}),
    do: "#{id} waits for the run in progress of its group #{group}."

  defp say_started(%{"id" => id}), do: "Started #{id}."

  defp follow_started(cx, run, %{watch: true}, _said), do: WorkflowRun.watch(cx, run)

  defp follow_started(cx, %{"id" => id} = run, _flags, said),
    do:
      Context.report_done(cx, run, "#{said} Follow it with `#{cx.program} workflow watch #{id}`.")

  defp list_runs([name], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags), "name" => name, "limit" => flags[:limit] || 20}

    with {:ok, %{"runs" => runs} = answer} <- Context.call(cx, "workflow_runs.list", input) do
      rows =
        for run <- runs,
            do: [
              run["id"],
              run["status"],
              Clock.ago(run["started_at"]),
              WorkflowRun.say_took(run),
              WorkflowRun.say_starter(run)
            ]

      Table.show(cx, answer,
        header: ["RUN", "STATUS", "STARTED", "TOOK", "BY"],
        rows: rows,
        empty: "#{name} hasn't run yet."
      )
    end
  end

  defp view([id], flags, cx) do
    with {:ok, run} <- fetch_run(cx, id, flags),
         do: Context.show(cx, run, &WorkflowRun.print(cx, &1))
  end

  defp watch([id], flags, cx) do
    with {:ok, run} <- fetch_run(cx, id, flags), do: WorkflowRun.watch(cx, run)
  end

  defp fetch_run(cx, id, flags),
    do: Context.call(cx, "workflow_runs.get", %{"owner" => Context.owner(cx, flags), "run" => id})

  defp cancel([id], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags), "run" => id}

    with {:ok, run} <- Context.call(cx, "workflow_runs.cancel", input),
         do: Context.report_done(cx, run, "#{id} is #{run["status"]}.")
  end

  defp rerun([id], flags, cx) do
    input = Context.put(%{"owner" => Context.owner(cx, flags), "run" => id}, "jobs", flags[:job])

    with {:ok, run} <- Context.call(cx, "workflow_runs.rerun", input),
         do: follow_started(cx, run, flags, "Running jobs of #{id} again.")
  end

  defp stats([name], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags), "name" => name}

    with {:ok, stats} <- Context.call(cx, "workflow_runs.stats", input),
         do: Context.show(cx, stats, &WorkflowRun.print_stats(cx, &1))
  end
end
