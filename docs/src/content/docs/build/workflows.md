---
title: Run workflows
description: Run agents in a fixed order. A workflow can send work back to an earlier job and run a job many times at once.
sidebar:
  order: 6
---

A workflow runs agents and commands in an order that you write down. A workflow has jobs, and
each job has steps that ask agents or run commands. A job can start after other jobs finish, read what those jobs returned, and
send work back to an earlier job when the work isn't done.

Agents never decide which job runs next. Each `if` and `send-back` is an expression that reads the
run's inputs and the outputs of earlier steps and jobs. When the inputs and the agents' answers
are the same, a run takes the same path.

## Write a workflow

Each file in `workflows/` is a workflow that the deployment owns. The file's name is the
workflow's name. This example needs three agents in the deployment's org, named `triager`,
`coder` and `reviewer`:

```yaml title="~/.config/wardrik/workflows/fix-issue.yaml"
description: Triage an issue, fix it, and review the fix.
on:
  workflow_dispatch:
    inputs:
      issue:
        description: The issue to fix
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
    steps:
      - id: fix
        agent: coder
        prompt: |
          Fix this: ${{ needs.triage.outputs.summary }}
          ${{ sent_back.feedback }}
        outputs:
          branch: {type: string}
    outputs:
      branch: ${{ steps.fix.outputs.branch }}
  review:
    needs: code
    steps:
      - id: review
        agent: reviewer
        prompt: Review the change in ${{ needs.code.outputs.branch }}.
        outputs:
          verdict: {type: string, enum: [approve, changes]}
          notes: {type: string}
    send-back:
      to: code
      if: ${{ steps.review.outputs.verdict == 'changes' }}
      feedback: ${{ steps.review.outputs.notes }}
      max-iterations: 3
```

Run `wardrik reload` after you add or change a file. The workflow then appears on the dashboard's
Workflows page, where you can run it. If a file isn't a valid workflow, the reload names the file
and says what to fix, and the deployment keeps the workflows that it read before.

You can also save workflows while the deployment runs, on the Workflows page or through the
[HTTP API](/reference/http-api/#workflows). Each org and each person can save their own workflows.

You can't save a workflow for the deployment with the same name as a file in `workflows/`, because
the file defines that workflow. To change the workflow without editing its file, save your version
under a new name.

## Ask agents

A step with `agent:` sends its `prompt` to the agent and waits for the answer.

- `agent` is the name of an agent in the org of the workflow's owner, or the agent's ID. The
  deployment's workflows use the agents of the deployment's own org.
- Each step of each run asks the agent in a new conversation, so steps don't share history. Put
  everything that a step needs in its prompt.
- If the step has no `outputs`, the step has one output, `text`, which is the agent's answer.
- If the step has `outputs`, the agent must return each output with the tool `workflow_result`.
  Each output is a JSON Schema. The tool refuses outputs that don't match their schemas, so the
  agent can correct them. If the agent answers without returning the outputs, the step fails.

## Call tools

A step with `uses: tool/NAME` has an agent call one of its tools itself, without asking its
model. Give the tool's arguments under `with`:

```yaml
      - id: issue
        uses: tool/github/create_issue
        agent: triager
        with:
          repo: acme/app
          title: Fix ${{ needs.triage.outputs.summary }}
          labels: [bug]
```

- `NAME` is the tool's name in policies, such as `github/create_issue` or `read_file`.
- `agent` is the agent whose tool it is. The call uses the agent's tools, accounts and
  [policy](/reference/policies/).
- If a rule of the agent's policy allows the call, the call runs. If no rule allows it, the call
  waits for a person to approve it, and the run waits with it. The policy's `default` doesn't
  allow such a call, and neither does an agent without a policy. So a workflow runs a tool without
  asking only where a rule says so.
- If the policy or a person refuses the call, the step fails.
- Each value under `with` can contain expressions. A value that is only one expression keeps the
  expression's type, such as a number, a list or a map. For example,
  `assignees: ${{ fromJSON(needs.triage.outputs.owners) }}` gives a list.
- The step has one output, `result`, which is the tool's answer. If the answer is JSON text, read
  it with `fromJSON(steps.issue.outputs.result)`.

## Run commands

A step with `run:` runs a shell script on the job's runner. The job's `runs-on` names the runner,
which `config.yaml` declares in [`runners`](/reference/config/#runners). This partial example
shows one job of a workflow's `jobs`, and needs a runner named `app`:

```yaml
  test:
    runs-on: app
    env:
      REPO: https://github.com/acme/app
    steps:
      - run: git clone "$REPO" app
      - id: tests
        working-directory: app
        run: |
          npm ci
          echo "failed=$(npm test 2>&1 | grep -c FAIL)" >> "$WARDRIK_OUTPUT"
        env:
          GH_TOKEN: ${{ secrets.GH_TOKEN }}
```

- The script runs with `bash -e -o pipefail`, or with `sh -e` if the runner has no `bash`. The
  first command that fails stops the script, and the step fails.
- The script can't contain `${{ }}`. To give the script a value, set it in `env` and read it as
  `$NAME`. This way, no input or agent answer can change the commands that the script runs.
- The script writes outputs to the file in `$WARDRIK_OUTPUT` as `name=value` lines. Later steps
  read them in `steps.ID.outputs.NAME`.
- The script can write Markdown for people to the file in `$WARDRIK_SUMMARY`. The run keeps it
  in the step's `summary`.
- `secrets.NAME` reads the secret `NAME` that the person who started the run can use, sealed
  `--for api_key`. The step's log hides the secret's value.
- The jobs of one run that have the same `runs-on` run on the same machine, so they share its
  files. Each run gets new machines, and Wardrik deletes them when the run ends.

## Keys

| Workflow key | Description |
| --- | --- |
| `name` | The workflow's name. In a file, leave it out or make it the same as the file's name. |
| `description` | What the workflow does, for people. |
| `env` | Environment variables for every `run:` step. |
| `on` | `workflow_dispatch` with its `inputs`, `schedule` and `webhook`. You can always start a run by hand. See [Start runs on a schedule or a webhook](#start-runs-on-a-schedule-or-a-webhook). |
| `run-name` | The title of each run, such as `Fix ${{ event.data.issue.shortId }}`. It may read `inputs`, `event` and `run`. Without it, each run's title is the workflow's name. |
| `concurrency` | A group whose runs run one at a time, or a map with `group` and `cancel-in-progress`. See [Run one at a time](#run-one-at-a-time). |
| `jobs` | The jobs, by ID. An ID starts with a letter or `_`, and contains only letters, digits, `_` and `-`. |

| Input key | Description |
| --- | --- |
| `type` | `string` (default), `boolean`, `number` or `choice`. |
| `options` | The values that a `choice` input can take. |
| `required` | A run can't start without this input, unless the input has a `default`. |
| `default` | The value that the input takes when a run doesn't give one. |
| `description` | What the input is, for people. |

| Job key | Description |
| --- | --- |
| `steps` | The job's steps, which run in order. |
| `needs` | A job, or a list of jobs, that must finish before this job starts. |
| `runs-on` | The runner that the job's `run:` steps run on. Required when the job has a `run:` step. |
| `env` | Environment variables for the job's `run:` steps, in addition to the workflow's. |
| `if` | The job runs only when this expression is true. Otherwise the job is skipped. |
| `outputs` | Values that later jobs read in `needs.JOB.outputs`. Usually they come from the job's steps. |
| `send-back` | Sends the work back to an earlier job. See [Send work back](#send-work-back). |
| `strategy` | Runs the job once for each combination of a matrix. See [Run a job many times](#run-a-job-many-times). |
| `timeout-minutes` | The most minutes that each step can take, unless the step sets its own. Default: `360`. |
| `continue-on-error` | When the job fails, the run continues and counts the job as succeeding. |
| `name` | The job's name, for people. Default: the job's ID. |

| Step key | Description |
| --- | --- |
| `agent` | The agent to ask, or the agent whose tool a `uses:` step calls. |
| `prompt` | The message to send to the agent. |
| `outputs` | The values that the agent must return, each as a JSON Schema. |
| `uses` | The tool to call, in the form `tool/NAME`. See [Call tools](#call-tools). |
| `with` | The arguments of the tool that a `uses:` step calls. |
| `run` | The shell script to run. A step has one of `run`, `uses`, or `agent` with `prompt`. |
| `env` | Environment variables for a `run:` step, in addition to the job's and the workflow's. |
| `working-directory` | The directory that a `run:` step starts in, relative to the machine's directory. |
| `id` | The name that later steps and the job's `outputs` use for the step, such as `steps.ID.outputs.NAME`. Default: `step-1`, `step-2` and so on. |
| `if` | The step runs only when this expression is true. |
| `timeout-minutes` | The most minutes that the step can take. Default: the job's `timeout-minutes`. |
| `continue-on-error` | When the step fails, the job continues and counts the step as succeeding. |
| `name` | The step's name, for people. Default: the step's ID. |

## Expressions

`if`, `env`, `outputs`, `prompt`, `with`, `send-back` and `strategy.matrix` can contain expressions in
`${{ }}`.
See [Expressions](/reference/expressions/) for the operators and functions. Expressions can read
these contexts:

- `inputs` contains the run's inputs.
- `event` contains what started the run. For a webhook, it is the request's JSON body. For a
  schedule, it is `{schedule: CRON}`. For a run that someone started, it is `null`.
- `needs` contains, for each job that this job needs, the job's `outputs` and its `result`. The
  result is `success`, `failure`, `cancelled` or `skipped`.
- `steps` contains, for each earlier step of the job, the step's `outputs`, its `outcome` and its
  `conclusion`. The conclusion is the same as the outcome, unless `continue-on-error` turned a
  failure into a success.
- `job` contains the job's `status`. The functions `success()`, `failure()`, `cancelled()` and
  `always()` read the job's status.
- `run` contains the run's `id` and the workflow's `name`.
- `env` contains the workflow's and the job's `env`.
- `secrets` contains the secrets that the person who started the run can use. `if` can't read
  `secrets`.
- `sent_back` contains what a send-back passed to the job. See [Send work back](#send-work-back).
- `matrix` contains the values of the combination that the job runs for, in a job with a
  `strategy`.

## Send work back

A job with `send-back` can send work back to an earlier job. For example, a review job can send a
change back to the job that wrote the change. In the example above, the `review` job sends the
work back to the `code` job when the reviewer asks for changes.

- `to` is the job to run again. This job must need the `to` job, directly or through other jobs.
- `if` is read after the job's steps finish. When `if` is true, the `to` job runs again, and so
  does every job after it, including this job.
- `feedback` is the text that the `to` job reads in `sent_back.feedback` when it runs again.
- `max-iterations` is the most times that the `to` job can run, counting its first run. When this
  job would send the work back after that, this job fails instead. Default: `3`.

While a job runs again, `sent_back` contains these values:

- `from` is the job that sent the work back.
- `feedback` is the send-back's `feedback`.
- `iteration` is the number of the job's current run. It is `2` the first time that the job runs
  again.

The first time that a job runs, `sent_back` is `null`.

## Run a job many times

A job with `strategy.matrix` runs once for each combination of the matrix's values. The job's
steps read the combination's values in `matrix`. This partial example shows one job of a
workflow's `jobs`:

```yaml
  research:
    strategy:
      matrix:
        rival: [acme, globex, initech]
      max-parallel: 2
    steps:
      - agent: researcher
        prompt: Find what ${{ matrix.rival }} shipped this week.
```

- `matrix` is a map of names to lists of values. Wardrik makes every combination of the values.
- `exclude` is a list of combinations to remove. Wardrik removes each combination that has every
  value that an entry names.
- `include` is a list of values to add. If an entry's values match existing combinations, Wardrik
  adds the entry's other values to those combinations. If an entry matches no combination, the
  entry becomes a combination of its own.
- `matrix` can instead be an expression that returns such a map, such as
  `${{ fromJSON(needs.plan.outputs.tasks) }}`. Wardrik reads the expression when the job starts.
- When `fail-fast` is `true`, one failed combination cancels the other combinations. Default:
  `true`.
- `max-parallel` is the most combinations that run at the same time. Default: all of them.
- A matrix can have at most 256 combinations. The job's outputs are the outputs of every
  combination, merged in order.

## Run one at a time

`concurrency` names a group whose runs run one at a time, such as the deploys to one
environment:

```yaml
concurrency: deploy-${{ inputs.environment }}
```

- A run whose group has a run in progress waits, with the status `pending`. When the run in
  progress ends, the pending run starts.
- A group has one pending run at most. A newer run cancels the pending one and waits in its
  place, so the newest run is the one that runs next.
- The group can contain expressions that read `inputs`, `event` and `run`. Runs whose groups
  differ run at the same time.
- Each owner's groups are separate, so two owners can use the same group name.

To cancel the run in progress, and any pending run, when a new run starts, set
`cancel-in-progress`:

```yaml
concurrency:
  group: preview-${{ event.pull_request.number }}
  cancel-in-progress: true
```

## Run a workflow

You can start a run in four ways:

- On the dashboard's Workflows page, open the workflow, press Run workflow, fill in its inputs, and press Run. The
  page shows each job, step and answer while the run continues. You can cancel the run, or run its
  failed jobs again.
- Ask the assistant. The assistant can write, explain, change and run workflows, and it can
  explain why a run failed. It asks you before it saves a workflow.
- Run `wardrik workflow run NAME --watch`. See [the CLI](/reference/cli/#workflows).
- Use the [HTTP API](/reference/http-api/#workflows).

A run acts as the person who started it. Each agent step can do only what that person is allowed
to do.

Wardrik saves the run's state before each step, so a run continues after the deployment restarts.
When you run the failed jobs again, Wardrik reruns each job that failed and every job after it.
The jobs that succeeded keep their outputs.

## Start runs on a schedule or a webhook

A workflow's `on` can start runs without a person. `schedule` starts a run at set times, and
`webhook` starts a run for each request that a service sends to the workflow's webhook URL.

```yaml
on:
  schedule:
    - cron: "0 9 * * 1-5"
      timezone: Europe/Paris
  webhook:
    secret: ${GITHUB_WEBHOOK_SECRET}
    verify: hmac
    header: X-Hub-Signature-256
    prefix: sha256=
    when: event.action == 'opened'
```

| Schedule key | Description |
| --- | --- |
| `cron` | A cron expression, such as `"0 9 * * 1-5"`, or a name such as `"@daily"`. |
| `timezone` | The time zone that the cron expression is read in. Default: the deployment's `timezone`. |

| Webhook key | Description |
| --- | --- |
| `secret` | The name of the signing secret, in the form `${NAME}`. The secret belongs to the workflow's owner, and is stored with `--for signing_secret`. |
| `verify` | How a request proves that it knows the secret: `shared` (default), `standard` or `hmac`. [An agent's webhook](/build/triggers/) describes each value. |
| `header` | With `verify: hmac`, the header that holds the signature. |
| `prefix` | With `verify: hmac`, the text before the signature in the header, such as `sha256=`. |
| `when` | An expression on `event`, the request's JSON body. Only requests for which it is true start a run. |

The service sends its requests to `POST /v1/owners/OWNER/workflows/NAME/hook`. The
[HTTP API](/reference/http-api/#deliver-a-webhook-to-a-workflow) describes the request. A
request that is sent twice starts one run.

These runs give no inputs, so each input takes its default. A workflow with a `schedule` or a
`webhook` can't have a required input without a `default`.

A run that a schedule or a webhook starts acts as the person who saved the workflow last. A run of
a workflow in the deployment's `workflows/` directory acts as the deployment. The agent steps of a
webhook run treat what they are asked as coming from outside, and an agent's policies for outside
content apply to them. The dashboard, `wardrik workflow runs` and
`wardrik workflow view` show `webhook` or `schedule` as who started the run.

## See how runs go

The Workflows page draws the open run as a graph of its jobs. The graph changes as soon as a job
or step starts or ends. Press a job to see its steps, what each step printed, how long each step
took, and the tokens and cost of each agent step.

Under the graph, a table shows how the workflow's last 50 runs went. For each job and each step,
the table shows how many times it ran, how many of those runs succeeded, and its median and
95th-percentile durations. It also shows how often a send-back ran a job again, and the tokens
and cost of one run of each agent step. Each box in the graph shows the job's median duration and
how many of its runs succeeded. The assistant reads the same numbers, and the HTTP API returns
them from [`GET /v1/owners/{owner}/workflows/{name}/stats`](/reference/http-api/#read-a-workflows-stats).
