defmodule Wardrik.Workflows.Contexts do
  @moduledoc false

  alias Wardrik.Expression
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun

  @doc "Returns what a job's `if` reads. `env` holds the workflow's env, rendered without secrets."
  @spec for_job(Run.t(), Job.t()) :: Expression.contexts()
  def for_job(%Run{} = run, %Job{} = job) do
    contexts = base(run, job)
    env = render_env(run.workflow.env, contexts)
    Map.put(contexts, "env", env)
  end

  @doc "Returns the contexts every expression of a job reads, without `env`, `steps` or `secrets`."
  @spec base(Run.t(), Job.t()) :: Expression.contexts()
  def base(%Run{} = run, %Job{} = job) do
    %{
      "inputs" => run.inputs,
      "event" => run.event,
      "run" => %{"id" => run.id, "name" => run.workflow.name},
      "needs" => Map.new(job.needs, &{&1, describe_need(run.jobs[&1])}),
      "job" => %{"status" => describe_needs(run, job)},
      "sent_back" => run.sent_back[job.id]
    }
  end

  @doc "Returns what `steps` reads for the steps that ran."
  @spec steps([StepRun.t()]) :: map()
  def steps(step_runs) do
    Map.new(step_runs, fn %StepRun{} = step ->
      {step.id,
       %{
         "outputs" => step.outputs,
         "outcome" => Atom.to_string(step.outcome),
         "conclusion" => Atom.to_string(step.conclusion)
       }}
    end)
  end

  @doc "Returns `failure` once a step's conclusion is a failure, and `success` until then."
  @spec describe_steps([StepRun.t()]) :: String.t()
  def describe_steps(step_runs) do
    if Enum.any?(step_runs, &(&1.conclusion == :failure)), do: "failure", else: "success"
  end

  @doc """
  Returns `true` if a job or step with the `if` `expression` runs. An `if` that calls no status
  function runs only while `job.status` is `success`.
  """
  @spec run?(Expression.t(), Expression.contexts()) :: boolean()
  def run?(expression, contexts) do
    if Expression.checks_status?(expression),
      do: Expression.true?(expression, contexts),
      else: succeeding?(contexts) and Expression.true?(expression, contexts)
  end

  @doc "Renders each value of `templates`. A template that can't be rendered renders as nothing."
  @spec render_env(map(), Expression.contexts()) :: %{String.t() => String.t()}
  def render_env(templates, contexts) do
    Map.new(templates, fn {name, template} ->
      case Expression.Template.render(template, contexts) do
        {:ok, text} -> {name, text}
        {:error, _why} -> {name, ""}
      end
    end)
  end

  @doc "Renders each value of `templates`, or returns the first that can't be rendered."
  @spec render_all(map(), Expression.contexts()) :: {:ok, map()} | {:error, String.t()}
  def render_all(templates, contexts) do
    Enum.reduce_while(templates, {:ok, %{}}, fn {name, template}, {:ok, rendered} ->
      case Expression.Template.render(template, contexts) do
        {:ok, text} -> {:cont, {:ok, Map.put(rendered, name, text)}}
        {:error, why} -> {:halt, {:error, "#{name} couldn't be written: #{why}"}}
      end
    end)
  end

  defp succeeding?(%{"job" => %{"status" => "success"}}), do: true
  defp succeeding?(_contexts), do: false

  defp describe_need(%JobRun{} = job),
    do: %{"outputs" => job.outputs, "result" => Atom.to_string(job.status)}

  defp describe_needs(run, job) do
    job.needs
    |> Enum.map(&run.jobs[&1].status)
    |> Enum.reduce("success", &combine/2)
  end

  defp combine(_status, "cancelled"), do: "cancelled"
  defp combine(:cancelled, _combined), do: "cancelled"
  defp combine(:failure, _combined), do: "failure"
  defp combine(_status, "failure"), do: "failure"
  defp combine(:skipped, _combined), do: "skipped"
  defp combine(_status, combined), do: combined
end
