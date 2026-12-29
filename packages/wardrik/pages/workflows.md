# Run workflows

A workflow runs several agents in an order that you write down. Use one when the steps are always the
same, such as sorting a customer's message, drafting an answer and checking the draft.

- A **workflow** has **jobs**. A job can start after other jobs finish, and read what they returned.
- A job has **steps**. A step asks an agent, calls one of an agent's tools, or runs a shell script.
- A **run** is one time through the workflow, with its own inputs.

Agents never decide which job runs next. The workflow does, from its inputs and the agents' answers.

## Write a workflow

This workflow has two jobs. The first asks the agent `triager` what a message is about. The second gives
that answer to the agent `support`, which writes a reply.

Start a new IEx session with `ANTHROPIC_API_KEY` set, and paste this:

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

{:ok, _pid} =
  Wardrik.start_link(
    name: MyApp.AgentRuntime,
    authorizer: {Wardrik.Authorizer.AllowAll, []},
    resolver: {Wardrik.Resolver.Nobody, []}
  )

scope = Wardrik.as(MyApp.AgentRuntime, "maria")

# The agents that the steps ask.
{:ok, _agent} = Wardrik.Agent.define(scope, "triager", model: "anthropic:claude-haiku-4-5")
{:ok, _agent} = Wardrik.Agent.define(scope, "support", model: "anthropic:claude-haiku-4-5")

workflow = %{
  "on" => %{"workflow_dispatch" => %{"inputs" => %{"message" => %{"required" => true}}}},
  "jobs" => %{
    "triage" => %{
      "steps" => [
        %{
          "id" => "read",
          "agent" => "triager",
          "prompt" => "In a few words, what does this customer want? ${{ inputs.message }}"
        }
      ],
      # What later jobs can read from this job.
      "outputs" => %{"topic" => "${{ steps.read.outputs.text }}"}
    },
    "answer" => %{
      # This job starts after the job "triage" ends.
      "needs" => "triage",
      "steps" => [
        %{
          "id" => "write",
          "agent" => "support",
          "prompt" => """
          Write a two-sentence reply to this customer: ${{ inputs.message }}
          They want: ${{ needs.triage.outputs.topic }}
          Say that a person will check the order. Don't promise anything else.
          """
        }
      ],
      "outputs" => %{"reply" => "${{ steps.write.outputs.text }}"}
    }
  }
}

# The owner is whoever keeps the workflow, such as a user or a team of your app.
{:ok, _entry} = Wardrik.Workflows.put(scope, owner: "acme", name: "reply", workflow: workflow)
```

Text in `${{ }}` is an expression. Wardrik fills it in when the step runs. `Wardrik.Workflow` lists every
key of a workflow, and `Wardrik.Expression` lists what an expression can hold.

## Run it

Start a run with its inputs, then follow the run until it ends:

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, run} =
  Wardrik.Workflows.run(scope,
    owner: "acme",
    name: "reply",
    inputs: %{"message" => "My order 1042 never arrived. Can I have my money back?"}
  )

{:ok, changes} = Wardrik.WorkflowRuns.stream_get(scope, owner: "acme", run: run.id)
finished = Enum.find(changes, &(&1.status in [:success, :failure, :cancelled]))

answer = Enum.find(finished.jobs, &(&1["id"] == "answer"))
IO.puts(answer["outputs"]["reply"])
```

The stream gives a `Wardrik.WorkflowRun` each time the run changes. The run acts for Maria, because Maria
started it. It continues after a restart when you [keep Wardrik's data on disk](storage.md).

## Name the agents

A step's `agent:` is the agent's ID, such as `triager` above. In an app where each team names its own
agents, two teams can each have a "triager" with different IDs. An **agent directory** finds the ID from
the workflow's owner and the name that the owner uses:

```elixir
defmodule MyApp.AgentNames do
  @behaviour Wardrik.AgentDirectory

  @impl true
  def find(%Wardrik.AgentDirectory.Request{owner: owner, name: name}, _opts) do
    # owner is "acme", the workflow's owner. name is "triager", from the step's agent: key.
    case MyApp.Repo.get_by(MyApp.Agent, owner: owner, name: name) do
      nil -> :error
      agent -> {:ok, agent.id}
    end
  end
end
```

Give the module to Wardrik with `directory: {MyApp.AgentNames, []}`.

## Do more in a workflow

| To | Read |
| --- | --- |
| Get checked fields from an agent instead of text | `Wardrik.Workflow.Ask` |
| Call an agent's tool without asking its model | `Wardrik.Workflow.Call` |
| Run shell scripts, and choose the machine that runs them | `Wardrik.Workflow.Shell`, `Wardrik.Runner` |
| Send work back to an earlier job | `Wardrik.Workflow.SendBack` |
| Start runs on a schedule or from a webhook | `Wardrik.Workflow.Triggers` |
| Run a job many times at once | `Wardrik.Workflow.Strategy` |
| Run one run of a group at a time | `Wardrik.Workflow.Concurrency` |
| List, cancel and rerun runs | `Wardrik.WorkflowRuns` |

## Next

[Policies](policies.md) decides what the agents in a workflow, and every other agent, may do.
