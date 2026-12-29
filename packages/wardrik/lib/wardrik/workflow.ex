defmodule Wardrik.Workflow do
  @moduledoc """
  A list of jobs that always run in the same order, such as "find the problem, fix it, review the
  fix". Use a workflow when you want to decide the steps yourself, and let agents do the work
  inside each step.

  A workflow looks like the file of a CI pipeline. It has jobs, each job has steps, and each step
  runs a shell script (`run:`) or asks an agent (`agent:`). A job can wait for other jobs, and can
  send work back to an earlier one.

  [Run workflows](workflows.md) writes a first workflow and runs it. `Wardrik.Workflows` saves
  workflows and starts runs, and `Wardrik.WorkflowRuns` follows the runs. This page lists every
  key. `decode/1` reads a workflow from a map with string keys, such as this one from a YAML file:

      name: fix-issue
      on:
        workflow_dispatch:
          inputs:
            issue:
              required: true
      jobs:
        triage:
          steps:
            - id: read
              agent: triager
              prompt: Read issue ${{ inputs.issue }} and say what's wrong.
              outputs:
                summary: {type: string}
          outputs:
            summary: ${{ steps.read.outputs.summary }}
        code:
          needs: triage
          runs-on: ubuntu
          steps:
            - run: git clone "$REPO" app
              env:
                REPO: https://github.com/acme/app
            - id: fix
              agent: coder
              prompt: |
                Fix this in app: ${{ needs.triage.outputs.summary }}
                ${{ sent_back.feedback }}
        review:
          needs: code
          steps:
            - id: review
              agent: reviewer
              prompt: Review the change.
              outputs:
                verdict: {type: string, enum: [approve, changes]}
                notes: {type: string}
          send-back:
            to: code
            if: ${{ steps.review.outputs.verdict == 'changes' }}
            feedback: ${{ steps.review.outputs.notes }}

  Every decision about what runs next is an expression on values that the workflow, its inputs,
  scripts and agents' checked outputs give. An agent never picks the next job.

  ## Keys

    * `name` - the workflow's name. It names its runs.
    * `description` - what the workflow does, for people.
    * `run-name` - the title of each run, for people. It may read `inputs`, `event` and `run`, for
      example `Fix ${{ event.data.issue.shortId }}`. A run's title is written as the run starts.
      Without `run-name`, each run's title is the workflow's name.
    * `on` - what starts a run. `workflow_dispatch` takes `inputs`, each a
      `Wardrik.Workflow.Input`. A run can always be started by hand. `schedule` starts runs at
      set times, and `webhook` starts one for each request sent to the workflow's webhook. See
      `Wardrik.Workflow.Triggers`.
    * `env` - environment variables for every `run:` step.
    * `concurrency` - the group whose runs run one at a time. See
      `Wardrik.Workflow.Concurrency`.
    * `jobs` - a map of job IDs to `Wardrik.Workflow.Job`. A job ID starts with a letter or `_`
      and holds only letters, digits, `_` and `-`. The workflow lists its jobs with each one after
      the jobs that it needs, and jobs that need the same by ID.

  ## Expressions

  `run-name`, `if`, `env`, `outputs`, `prompt`, `with`, `send-back` and `strategy.matrix` can hold
  expressions in `${{ }}`. See `Wardrik.Expression`. Expressions read these contexts:

    * `inputs` - the run's inputs.
    * `event` - what started the run: a webhook request's JSON body, or `{schedule: CRON}` for a
      scheduled run. `null` for a run started by hand.
    * `run` - the run's `id` and the workflow's `name`.
    * `env` - the workflow's and the job's `env`.
    * `needs` - for each job this one needs, its `outputs` and its `result`: `success`, `failure`,
      `cancelled` or `skipped`.
    * `job` - the job's `status`: `success`, `failure` or `cancelled`. `success()`, `failure()`,
      `cancelled()` and `always()` read it.
    * `sent_back` - see `Wardrik.Workflow.SendBack`.
    * `steps` - for each earlier step of the job, its `outputs`, its `outcome` (how it ended) and
      its `conclusion` (the same, unless `continue-on-error` turned a failure into a success).
    * `secrets` - keys from `Wardrik.Keys`, such as `secrets.GITHUB_TOKEN`. Not in `if`.
    * `matrix` - the values of the combination a job with a `strategy` runs for. Not in the job's
      `if`. See `Wardrik.Workflow.Strategy`.

  A job's `if` and a step's `if` that call no status function run only after success, as if they
  were `success() && (...)`. Write `if: always()` for a step that runs after a failure too.
  """

  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Ask
  alias Wardrik.Workflow.Call
  alias Wardrik.Workflow.Concurrency
  alias Wardrik.Workflow.Fields
  alias Wardrik.Workflow.Input
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflow.SendBack
  alias Wardrik.Workflow.Step
  alias Wardrik.Workflow.Triggers

  @enforce_keys [:name, :run_name, :jobs]
  defstruct [
    :name,
    :run_name,
    :description,
    :concurrency,
    inputs: %{},
    triggers: [],
    env: %{},
    jobs: []
  ]

  @type t() :: %__MODULE__{
          name: String.t(),
          run_name: Wardrik.Expression.Template.t(),
          description: String.t() | nil,
          inputs: %{String.t() => Input.t()},
          triggers: [map()],
          env: %{String.t() => Wardrik.Expression.Template.t()},
          concurrency: Concurrency.t() | nil,
          jobs: [Job.t(), ...]
        }

  @keys ["name", "run-name", "description", "on", "env", "concurrency", "jobs"]
  @triggers ["workflow_dispatch", "schedule", "webhook"]
  @env_contexts ["inputs", "event", "run", "secrets"]
  @run_contexts ["inputs", "event", "run"]

  @doc """
  Reads a workflow from its fields. Returns `{:error, message}` for the first thing that doesn't
  read, with where it is, such as `jobs.review.send-back.to`.
  """
  @spec decode(term()) :: {:ok, t()} | {:error, String.t()}
  def decode(fields) when is_map(fields) do
    with :ok <- Fields.check_keys(fields, @keys, "the workflow"),
         {:ok, name} <- fetch_name(fields),
         {:ok, run_name} <- fetch_run_name(fields, name),
         {:ok, description} <- Fields.fetch_text(fields, "description", "the workflow"),
         {:ok, inputs, triggers} <- decode_on(Map.get(fields, "on", %{})),
         {:ok, env} <- Fields.fetch_templates(fields, "env", @env_contexts, "the workflow"),
         {:ok, concurrency} <- Concurrency.decode(fields["concurrency"]),
         {:ok, jobs} <- decode_jobs(fields),
         {:ok, jobs} <- check_needs(jobs),
         :ok <- check_send_backs(jobs) do
      {:ok,
       %__MODULE__{
         name: name,
         run_name: run_name,
         description: description,
         inputs: inputs,
         triggers: triggers,
         env: env,
         concurrency: concurrency,
         jobs: jobs
       }}
    end
  end

  def decode(_fields), do: {:error, "a workflow is a map with name and jobs"}

  @doc """
  Returns the run's inputs: each input given, read as its type, or its default. Refuses an input
  the workflow doesn't have, and a required one that's missing.
  """
  @spec read_inputs(t(), map()) :: {:ok, map()} | {:error, String.t()}
  def read_inputs(%__MODULE__{inputs: inputs}, given) when is_map(given) do
    with :ok <- check_given(inputs, given),
         do: Enum.reduce_while(inputs, {:ok, %{}}, &read_input(&1, &2, given))
  end

  defp read_input({name, input}, {:ok, values}, given) do
    value = Map.fetch(given, name)

    case Input.read(input, value) do
      {:ok, read} -> {:cont, {:ok, Map.put(values, name, read)}}
      {:error, why} -> {:halt, {:error, why}}
    end
  end

  @doc "Returns the job `id`."
  @spec fetch_job(t(), String.t()) :: {:ok, Job.t()} | :error
  def fetch_job(%__MODULE__{jobs: jobs}, id) do
    case Enum.find(jobs, &(&1.id == id)) do
      nil -> :error
      job -> {:ok, job}
    end
  end

  @doc "Returns the IDs of the jobs that need the job `id`, directly or through others."
  @spec downstream(t(), String.t()) :: [String.t()]
  def downstream(%__MODULE__{jobs: jobs}, id), do: find_downstream(jobs, [id], [])

  defp find_downstream(_jobs, [], found), do: Enum.reverse(found)

  defp find_downstream(jobs, [id | rest], found) do
    next =
      for job <- jobs, id in job.needs, job.id not in found, job.id not in rest, do: job.id

    find_downstream(jobs, rest ++ next, Enum.reverse(next, found))
  end

  defp check_given(inputs, given) do
    case Map.keys(given) -- Map.keys(inputs) do
      [] -> :ok
      [name | _rest] -> {:error, "the workflow has no input #{name}"}
    end
  end

  defp fetch_name(%{"name" => name}), do: Fields.check_name(name, "the workflow's name")
  defp fetch_name(_fields), do: {:error, "a workflow needs a name"}

  defp fetch_run_name(fields, name) do
    fields
    |> Map.put_new("run-name", name)
    |> Fields.fetch_template("run-name", @run_contexts, "the workflow")
  end

  @doc """
  Returns the title of a run that starts with `contexts`: its `inputs`, its `event` and `run`.
  Returns `{:error, message}` when `run-name` can't be written or writes nothing.
  """
  @spec write_title(t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def write_title(%__MODULE__{run_name: run_name}, contexts) do
    case Wardrik.Expression.Template.render(run_name, contexts) do
      {:ok, ""} -> {:error, "The run's name is empty. Change run-name so it writes some text."}
      {:ok, title} -> {:ok, title}
      {:error, why} -> {:error, "The run's name couldn't be written: #{why}"}
    end
  end

  @doc """
  Returns the names of the secrets that `job` reads as `secrets.NAME`, in its own expressions and
  in the workflow's `env`.
  """
  @spec list_secrets(t(), Job.t()) :: [String.t()]
  def list_secrets(%__MODULE__{env: env}, %Job{} = job) do
    templates =
      Map.values(env) ++
        Map.values(job.env) ++
        Map.values(job.outputs) ++
        Enum.flat_map(job.steps, &list_step_templates/1) ++
        list_send_back_templates(job.send_back)

    templates
    |> Enum.flat_map(&Template.properties(&1, "secrets"))
    |> Enum.uniq()
  end

  @doc "Returns the names of the secrets that any of the workflow's jobs reads as `secrets.NAME`."
  @spec list_secrets(t()) :: [String.t()]
  def list_secrets(%__MODULE__{jobs: jobs} = workflow) do
    jobs
    |> Enum.flat_map(&list_secrets(workflow, &1))
    |> Enum.uniq()
  end

  @doc "Returns the name of the signing secret that the workflow's webhook names, or `nil`."
  @spec name_hook_secret(t()) :: String.t() | nil
  def name_hook_secret(%__MODULE__{triggers: triggers}) do
    Enum.find_value(triggers, fn
      %{"webhook" => %{"secret" => "${" <> named}} -> String.trim_trailing(named, "}")
      _trigger -> nil
    end)
  end

  defp list_step_templates(%Step{} = step),
    do: Map.values(step.env) ++ list_action_templates(step.action)

  defp list_action_templates(%Ask{prompt: prompt}), do: [prompt]
  defp list_action_templates(%Call{} = call), do: Call.templates(call)
  defp list_action_templates(_action), do: []

  defp list_send_back_templates(%SendBack{feedback: %Template{} = feedback}), do: [feedback]
  defp list_send_back_templates(_send_back), do: []

  defp decode_on(on) when is_map(on) do
    with :ok <- Fields.check_keys(on, @triggers, "on"),
         {:ok, inputs} <- decode_dispatch(on["workflow_dispatch"]),
         {:ok, triggers} <- Triggers.decode(on),
         :ok <- check_defaults(inputs, triggers),
         do: {:ok, inputs, triggers}
  end

  defp decode_on(_on), do: {:error, "on is a map, such as workflow_dispatch: {inputs: ...}"}

  defp check_defaults(_inputs, []), do: :ok

  defp check_defaults(inputs, _triggers) do
    case Enum.find(inputs, fn {_name, input} -> input.required and is_nil(input.default) end) do
      nil ->
        :ok

      {name, _input} ->
        {:error,
         "on.workflow_dispatch.inputs.#{name}: a required input needs a default, because runs " <>
           "that a schedule or a webhook starts give no inputs"}
    end
  end

  defp decode_dispatch(nil), do: {:ok, %{}}

  defp decode_dispatch(%{} = dispatch) do
    with :ok <- Fields.check_keys(dispatch, ["inputs"], "on.workflow_dispatch") do
      dispatch
      |> Map.get("inputs", %{})
      |> decode_inputs()
    end
  end

  defp decode_dispatch(_dispatch), do: {:error, "on.workflow_dispatch is a map with inputs"}

  defp decode_inputs(inputs) when is_map(inputs) do
    Enum.reduce_while(inputs, {:ok, %{}}, fn {name, fields}, {:ok, decoded} ->
      case Input.decode(name, fields) do
        {:ok, input} -> {:cont, {:ok, Map.put(decoded, name, input)}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
  end

  defp decode_inputs(_inputs), do: {:error, "on.workflow_dispatch.inputs is a map"}

  defp decode_jobs(%{"jobs" => jobs}) when is_map(jobs) and map_size(jobs) > 0 do
    jobs
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, []}, fn {id, fields}, {:ok, decoded} ->
      case Job.decode("#{id}", fields) do
        {:ok, job} -> {:cont, {:ok, [job | decoded]}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
    |> order_jobs()
  end

  defp decode_jobs(_fields), do: {:error, "a workflow needs jobs, a map of at least one"}

  defp order_jobs({:ok, jobs}), do: {:ok, Enum.reverse(jobs)}
  defp order_jobs(error), do: error

  defp check_needs(jobs) do
    ids = Enum.map(jobs, & &1.id)

    with :ok <- check_known_needs(jobs, ids),
         do: order(jobs, [])
  end

  defp check_known_needs(jobs, ids) do
    Enum.find_value(jobs, :ok, fn job ->
      case job.needs -- ids do
        [] -> nil
        [missing | _rest] -> {:error, "jobs.#{job.id} needs #{missing}, which isn't a job"}
      end
    end)
  end

  defp order([], ordered), do: {:ok, ordered}

  defp order(jobs, ordered) do
    done = Enum.map(ordered, & &1.id)

    case Enum.split_with(jobs, &ready?(&1, done)) do
      {[], waiting} -> describe_cycle(waiting)
      {ready, waiting} -> order(waiting, ordered ++ ready)
    end
  end

  defp ready?(job, done), do: Enum.all?(job.needs, &(&1 in done))

  defp describe_cycle(waiting) do
    ids = Enum.map_join(waiting, ", ", & &1.id)

    {:error, "jobs #{ids} can never start, because what they need waits on them"}
  end

  defp check_send_backs(jobs) do
    Enum.find_value(jobs, :ok, fn job -> check_send_back(jobs, job) end)
  end

  defp check_send_back(_jobs, %Job{send_back: nil}), do: nil

  defp check_send_back(jobs, %Job{id: id, send_back: send_back}) do
    downstream = find_downstream(jobs, [send_back.to], [])

    if id in downstream,
      do: nil,
      else:
        {:error, "jobs.#{id}.send-back.to is #{send_back.to}, which isn't a job that #{id} needs"}
  end
end
