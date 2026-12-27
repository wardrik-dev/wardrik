defmodule WardrikWeb.RunStats do
  @moduledoc """
  Shows how the newest runs of a workflow went, as `workflow_runs.stats` gives them: a table with a
  row for each job and a row for each of its steps.

  Each row shows how many times the job or step ran, how many of those succeeded, its median and
  95th-percentile durations, and, for agent steps, the tokens and cost of one run on average. A
  job's row also shows in how many runs a send-back ran it again.
  """

  use Phoenix.Component

  import WardrikWeb.Components, only: [took: 1, tokens: 1, micro_usd: 1]

  attr :stats, :map,
    required: true,
    doc: "The workflow's stats, as `workflow_runs.stats` gives them."

  @spec table(map()) :: Phoenix.LiveView.Rendered.t()
  def table(assigns) do
    ~H"""
    <div class="card" id="workflow-stats">
      <header>
        <span>The last {@stats["runs"]} runs</span>
        <span class="sub">
          {say_share(@stats)} succeeded, median {say_median(@stats)}, p95 {say_p95(@stats)}
        </span>
      </header>
      <table class="list run-stats">
        <thead>
          <tr>
            <th>Job and step</th>
            <th class="num">Runs</th>
            <th class="num">Succeeded</th>
            <th class="num">Median</th>
            <th class="num">p95</th>
            <th class="num">Sent back</th>
            <th class="num">Tokens per run</th>
            <th class="num">Cost per run</th>
          </tr>
        </thead>
        <tbody :for={job <- @stats["jobs"]}>
          <tr class="job">
            <td>{job["name"]}</td>
            <td class="num">{job["runs"]}</td>
            <td class="num">{say_share(job)}</td>
            <td class="num">{say_median(job)}</td>
            <td class="num">{say_p95(job)}</td>
            <td class="num">{say_sent_back(job)}</td>
            <td class="num">{job |> add_job_usage() |> say_tokens(job["runs"])}</td>
            <td class="num">{job |> add_job_usage() |> say_cost(job["runs"])}</td>
          </tr>
          <tr :for={step <- job["steps"]} class="step">
            <td>{step["name"]}</td>
            <td class="num">{step["runs"]}</td>
            <td class="num">{say_share(step)}</td>
            <td class="num">{say_median(step)}</td>
            <td class="num">{say_p95(step)}</td>
            <td class="num"></td>
            <td class="num">{say_tokens(step["usage"], step["runs"])}</td>
            <td class="num">{say_cost(step["usage"], step["runs"])}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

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
