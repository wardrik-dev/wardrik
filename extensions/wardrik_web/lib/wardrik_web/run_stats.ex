defmodule WardrikWeb.RunStats do
  @moduledoc """
  Shows how the newest runs of a workflow went, from `workflow_runs.stats`: a section for each job,
  with a row for the whole job and a row for each of its steps.

  Each row shows how many times the job or step ran, how many of those succeeded, its median and
  95th-percentile durations, and, for agent steps, the tokens and cost of one run on average. A
  job's row also shows in how many runs a send-back ran it again.
  """

  use Phoenix.Component

  import WardrikWeb.SectionCard
  import WardrikWeb.Components, only: [took: 1, tokens: 1, micro_usd: 1]

  attr :stats, :map,
    required: true,
    doc: "The workflow's stats in the shape that `workflow_runs.stats` gives."

  @spec table(map()) :: Phoenix.LiveView.Rendered.t()
  def table(assigns) do
    ~H"""
    <.section_card id="workflow-stats" title={"The last #{@stats["runs"]} runs"}>
      <:facts>
        {say_share(@stats)} succeeded, median {say_median(@stats)}, p95 {say_p95(@stats)}
      </:facts>
      <.section
        :for={{job, index} <- Enum.with_index(@stats["jobs"])}
        id={"workflow-stats-#{index}"}
        label={job["name"]}
        count={length(job["steps"])}
        note={say_usual(job)}
        open
      >
        <.section_table id={"workflow-stats-#{index}-rows"} rows={list_rows(job)} even>
          <:col :let={row} label="Step"><span class={row.class}>{row.name}</span></:col>
          <:col :let={row} label="Runs" numeric>{row.ran["runs"]}</:col>
          <:col :let={row} label="Succeeded" numeric>{say_share(row.ran)}</:col>
          <:col :let={row} label="Median" numeric>{say_median(row.ran)}</:col>
          <:col :let={row} label="p95" numeric>{say_p95(row.ran)}</:col>
          <:col :let={row} label="Sent back" numeric>{row.sent_back}</:col>
          <:col :let={row} label="Tokens per run" numeric>
            {say_tokens(row.usage, row.ran["runs"])}
          </:col>
          <:col :let={row} label="Cost per run" numeric>{say_cost(row.usage, row.ran["runs"])}</:col>
        </.section_table>
      </.section>
    </.section_card>
    """
  end

  defp list_rows(job) do
    whole = %{
      name: "Whole job",
      class: "section-name",
      ran: job,
      usage: add_job_usage(job),
      sent_back: say_sent_back(job)
    }

    [whole | Enum.map(job["steps"], &describe_step/1)]
  end

  defp describe_step(step),
    do: %{name: step["name"], class: nil, ran: step, usage: step["usage"], sent_back: ""}

  @doc """
  Returns what a job's box says about the job's earlier runs: its median duration and how many of
  its runs succeeded, such as `median 12s, 92%`. Returns `""` when the job hasn't ended in any run.
  """
  @spec say_usual(map() | nil) :: String.t()
  def say_usual(%{"duration_ms" => %{"p50" => median}} = job),
    do: "median #{took(median)}, #{say_share(job)}"

  def say_usual(_job), do: ""

  defp say_share(%{"runs" => 0}), do: "—"
  defp say_share(%{"runs" => runs, "success" => success}), do: "#{round(success * 100 / runs)}%"

  defp say_median(%{"duration_ms" => %{"p50" => median}}), do: took(median)
  defp say_median(_ran), do: "—"

  defp say_p95(%{"duration_ms" => %{"p95" => slow}}), do: took(slow)
  defp say_p95(_ran), do: "—"

  defp say_sent_back(%{"sent_back" => 0}), do: "—"
  defp say_sent_back(%{"sent_back" => sent_back}), do: "#{sent_back}"

  defp add_job_usage(%{"steps" => steps}) do
    steps
    |> Enum.map(& &1["usage"])
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(nil, &add_usage/2)
  end

  defp add_usage(usage, nil), do: usage
  defp add_usage(usage, sum), do: Map.merge(sum, usage, fn _key, one, other -> one + other end)

  defp say_tokens(nil, _runs), do: "—"
  defp say_tokens(_usage, 0), do: "—"

  defp say_tokens(usage, runs),
    do: tokens(div(usage["input_tokens"] + usage["output_tokens"], runs))

  defp say_cost(nil, _runs), do: "—"
  defp say_cost(_usage, 0), do: "—"
  defp say_cost(usage, runs), do: micro_usd(div(usage["micro_usd"], runs))
end
