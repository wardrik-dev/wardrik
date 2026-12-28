defmodule Wardrik.Workflows.Steps do
  @moduledoc false

  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Ask
  alias Wardrik.Workflow.Attempt
  alias Wardrik.Workflow.Call
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflow.Result
  alias Wardrik.Workflow.SendBack
  alias Wardrik.Workflow.Step
  alias Wardrik.Workflows.Contexts
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun

  @hidden "***"

  @typedoc "How a job ended: its status, with its outputs or why it failed."
  @type ending() :: {:success | :failure, map()} | {:failure, String.t()}

  @doc """
  Runs the job's steps that haven't run in its current attempt, and returns how the job ended.
  Each step that ends is given to `:report` before the next starts.

  ## Options

    * `:scope` - whom the steps act for.
    * `:runner` - the runner that the job's `runs-on` names, or `nil`.
    * `:keys` - the `{module, opts}` of the `Wardrik.Keys` that `secrets` reads, or `nil`.
    * `:report` - called with each `Wardrik.Workflows.StepRun` as it ends.
    * `:instance` - for a job with a `strategy`, the index of the combination to run.
  """
  @spec run(Run.t(), Job.t(), keyword()) :: ending()
  def run(%Run{} = run, %Job{} = job, opts) do
    instance = opts[:instance]
    %JobRun{} = job_run = find_job_run(run, job, instance)

    with {:ok, secrets} <- fetch_secrets(run, job, opts[:keys]) do
      contexts =
        run
        |> Contexts.base(job)
        |> Map.put("matrix", job_run.matrix)

      workflow_env = Contexts.render_env(run.workflow.env, Map.put(contexts, "secrets", secrets))
      env_contexts = Map.merge(contexts, %{"secrets" => secrets, "env" => workflow_env})
      job_env = Contexts.render_env(job.env, Map.put(env_contexts, "steps", %{}))

      state = %{
        run: run,
        job: job,
        instance: instance,
        attempt: job_run.attempt,
        opts: opts,
        secrets: secrets,
        contexts: Map.put(env_contexts, "env", Map.merge(workflow_env, job_env)),
        done: job_run.steps
      }

      job.steps
      |> Enum.with_index()
      |> Enum.drop(length(job_run.steps))
      |> Enum.reduce(state, &run_step/2)
      |> conclude()
    end
  end

  defp run_step({%Step{} = step, index}, state) do
    contexts = step_contexts(state)

    step_run =
      if Contexts.run?(step.if, contexts),
        do: attempt(step, index, contexts, state),
        else: %StepRun{id: step.id, name: step.name, outcome: :skipped, conclusion: :skipped}

    :ok = state.opts[:report].(step_run)
    %{state | done: state.done ++ [step_run]}
  end

  defp attempt(step, index, contexts, state) do
    started_at = DateTime.truncate(DateTime.utc_now(), :millisecond)

    result =
      case Contexts.render_all(step.env, contexts) do
        {:ok, env} -> run_action(step, index, Map.merge(contexts["env"], env), state)
        {:error, why} -> Result.failure("The step's env #{why}")
      end

    describe_step(step, hide(result, state.secrets), started_at)
  end

  defp run_action(step, index, env, state) do
    %Job{} = job = state.job
    run = state.run
    contexts = step_contexts(state)

    attempt = %Attempt{
      key: attempt_key(run, job, state, index),
      scope: state.opts[:scope],
      owner: run.owner,
      runner: state.opts[:runner],
      machine: machine(run, job, state.instance),
      env: Map.merge(env, standard_env(run, job)),
      timeout: step.timeout || job.timeout,
      contexts: Map.put(contexts, "env", env)
    }

    action = step.action
    action.__struct__.run(action, attempt)
  end

  @doc """
  Returns the machine that a run's job runs on, shared by the run's jobs with its `runs-on`. Each
  combination of a job's matrix, its index given, runs on a machine of its own.
  """
  @spec machine(Run.t(), Job.t(), non_neg_integer() | nil) :: String.t() | nil
  def machine(_run, %Job{runs_on: nil}, _instance), do: nil
  def machine(%Run{id: id}, %Job{runs_on: runs_on}, nil), do: id <> "-" <> runs_on

  def machine(%Run{id: id}, %Job{id: job, runs_on: runs_on}, n),
    do: "#{id}-#{runs_on}-#{job}-#{n}"

  defp attempt_key(run, job, %{instance: nil, attempt: attempt}, index),
    do: "#{run.id}/#{job.id}/#{attempt}/#{index}"

  defp attempt_key(run, job, %{instance: n, attempt: attempt}, index),
    do: "#{run.id}/#{job.id}/#{attempt}/#{n}/#{index}"

  defp find_job_run(run, job, nil), do: run.jobs[job.id]
  defp find_job_run(run, job, n), do: Enum.at(run.jobs[job.id].instances, n)

  defp standard_env(run, job) do
    %{
      "CI" => "true",
      "WARDRIK_RUN_ID" => run.id,
      "WARDRIK_WORKFLOW" => run.workflow.name,
      "WARDRIK_JOB" => job.id
    }
  end

  defp describe_step(step, %Result{status: status} = result, started_at) do
    %StepRun{
      id: step.id,
      name: step.name,
      outcome: status,
      conclusion: conclude_step(status, step.continue_on_error),
      outputs: result.outputs,
      summary: result.summary,
      log: result.log,
      usage: result.usage,
      started_at: started_at,
      finished_at: DateTime.truncate(DateTime.utc_now(), :millisecond)
    }
  end

  defp conclude_step(:failure, true), do: :success
  defp conclude_step(status, _continue), do: status

  defp step_contexts(state) do
    state.contexts
    |> Map.put("steps", Contexts.steps(state.done))
    |> put_in(["job", "status"], Contexts.describe_steps(state.done))
  end

  defp conclude(state) do
    contexts = step_contexts(state)
    status = String.to_existing_atom(contexts["job"]["status"])

    case Contexts.render_all(state.job.outputs, contexts) do
      {:ok, outputs} -> decide(state.job.send_back, contexts, {status, outputs})
      {:error, why} -> {:failure, "The job's output #{why}"}
    end
  end

  defp decide(nil, _contexts, ending), do: ending

  defp decide(%SendBack{} = send_back, contexts, ending) do
    if Contexts.run?(send_back.if, contexts),
      do: write_feedback(send_back, contexts),
      else: ending
  end

  defp write_feedback(%SendBack{feedback: nil}, _contexts), do: {:send_back, nil}

  defp write_feedback(%SendBack{feedback: feedback}, contexts) do
    case Template.render(feedback, contexts) do
      {:ok, text} -> {:send_back, text}
      {:error, why} -> {:failure, "The send-back's feedback couldn't be written: #{why}"}
    end
  end

  defp fetch_secrets(run, job, keys) do
    run
    |> secret_names(job)
    |> Enum.reduce_while({:ok, %{}}, fn name, {:ok, secrets} ->
      case fetch_secret(keys, name, run.principal) do
        {:ok, value} -> {:cont, {:ok, Map.put(secrets, name, value)}}
        {:error, why} -> {:halt, {:failure, why}}
      end
    end)
  end

  defp fetch_secret(nil, name, _principal),
    do: {:error, "There's no secret #{name}: no keys are set up."}

  defp fetch_secret({module, opts}, name, principal) do
    case module.fetch(%Wardrik.Keys.Request{name: name, principal: principal}, opts) do
      {:ok, value} ->
        {:ok, value}

      {:error, :not_found} ->
        {:error, "There's no secret #{name}. Save it as a key named #{name}."}

      {:error, reason} ->
        {:error, "The secret #{name} can't be read: #{Wardrik.Reason.message(reason)}"}
    end
  end

  defp secret_names(run, job) do
    templates =
      Map.values(run.workflow.env) ++
        Map.values(job.env) ++
        Map.values(job.outputs) ++
        Enum.flat_map(job.steps, &step_templates/1) ++
        send_back_templates(job.send_back)

    templates
    |> Enum.flat_map(&Template.properties(&1, "secrets"))
    |> Enum.uniq()
  end

  defp step_templates(%Step{} = step), do: Map.values(step.env) ++ action_templates(step.action)

  defp action_templates(%Ask{prompt: prompt}), do: [prompt]
  defp action_templates(%Call{} = call), do: Call.templates(call)
  defp action_templates(_action), do: []

  defp send_back_templates(%SendBack{feedback: %Template{} = feedback}), do: [feedback]
  defp send_back_templates(_send_back), do: []

  defp hide(result, secrets) when map_size(secrets) == 0, do: result

  defp hide(%Result{} = result, secrets) do
    values =
      secrets
      |> Map.values()
      |> Enum.reject(&(&1 == ""))

    {kept, dropped} =
      Enum.split_with(result.outputs, fn {_name, value} -> not holds?(value, values) end)

    note =
      Enum.map_join(dropped, fn {name, _value} ->
        "\nThe output #{name} held a secret, so it was left out."
      end)

    %{
      result
      | outputs: Map.new(kept),
        summary: replace(result.summary, values),
        log: replace(result.log, values) <> note
    }
  end

  defp holds?(value, values) when is_binary(value),
    do: Enum.any?(values, &String.contains?(value, &1))

  defp holds?(value, values), do: holds?(JSON.encode!(value), values)

  defp replace(text, values), do: Enum.reduce(values, text, &String.replace(&2, &1, @hidden))
end
