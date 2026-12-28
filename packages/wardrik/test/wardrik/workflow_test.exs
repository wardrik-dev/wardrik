defmodule Wardrik.WorkflowTest do
  use ExUnit.Case, async: true

  alias Wardrik.Expression
  alias Wardrik.Expression.Template
  alias Wardrik.Workflow
  alias Wardrik.Workflow.Ask
  alias Wardrik.Workflow.Call
  alias Wardrik.Workflow.Job
  alias Wardrik.Workflow.SendBack
  alias Wardrik.Workflow.Shell
  alias Wardrik.Workflow.Step

  @factory %{
    "name" => "fix-issue",
    "on" => %{
      "workflow_dispatch" => %{
        "inputs" => %{
          "issue" => %{"required" => true},
          "level" => %{"type" => "choice", "options" => ["low", "high"], "default" => "low"}
        }
      }
    },
    "jobs" => %{
      "triage" => %{
        "steps" => [
          %{
            "id" => "read",
            "agent" => "triager",
            "prompt" => "Read issue ${{ inputs.issue }}.",
            "outputs" => %{"summary" => %{"type" => "string"}}
          }
        ],
        "outputs" => %{"summary" => "${{ steps.read.outputs.summary }}"}
      },
      "code" => %{
        "needs" => "triage",
        "runs-on" => "ubuntu",
        "steps" => [
          %{"run" => "git clone \"$REPO\" app", "env" => %{"REPO" => "https://example.test/app"}},
          %{
            "id" => "fix",
            "agent" => "coder",
            "prompt" => "Fix ${{ needs.triage.outputs.summary }}"
          }
        ]
      },
      "review" => %{
        "needs" => ["code"],
        "steps" => [
          %{
            "id" => "review",
            "agent" => "reviewer",
            "prompt" => "Review it.",
            "outputs" => %{
              "verdict" => %{"type" => "string", "enum" => ["approve", "changes"]},
              "notes" => %{"type" => "string"}
            }
          }
        ],
        "send-back" => %{
          "to" => "code",
          "if" => "${{ steps.review.outputs.verdict == 'changes' }}",
          "feedback" => "${{ steps.review.outputs.notes }}"
        }
      }
    }
  }

  defp decode_with(path, value) do
    @factory
    |> put_in(path, value)
    |> Workflow.decode()
  end

  test "reads jobs, steps, outputs and send-back, with each job after the jobs it needs" do
    assert {:ok, %Workflow{name: "fix-issue", jobs: jobs} = workflow} = Workflow.decode(@factory)
    assert Enum.map(jobs, & &1.id) == ["triage", "code", "review"]

    assert {:ok, %Job{needs: ["triage"], runs_on: "ubuntu", steps: [clone, fix]}} =
             Workflow.fetch_job(workflow, "code")

    assert %Step{id: "step-1", action: %Shell{script: "git clone \"$REPO\" app"}} = clone
    assert %Step{id: "fix", action: %Ask{agent: "coder", outputs: %{}}} = fix

    assert {:ok, %Job{send_back: %SendBack{to: "code", max_iterations: 3}}} =
             Workflow.fetch_job(workflow, "review")

    assert Workflow.downstream(workflow, "triage") == ["code", "review"]
  end

  test "reads a run's inputs with their types and defaults" do
    {:ok, workflow} = Workflow.decode(@factory)

    assert Workflow.read_inputs(workflow, %{"issue" => 42}) ==
             {:ok, %{"issue" => "42", "level" => "low"}}

    assert Workflow.read_inputs(workflow, %{}) == {:error, "the input issue is required"}

    assert Workflow.read_inputs(workflow, %{"issue" => "1", "level" => "max"}) ==
             {:error, "level is one of low, high"}

    assert Workflow.read_inputs(workflow, %{"issue" => "1", "other" => "x"}) ==
             {:error, "the workflow has no input other"}
  end

  test "reads each type of input from text or from its own type" do
    inputs = %{
      "flag" => %{"type" => "boolean"},
      "count" => %{"type" => "number", "default" => "2"},
      "label" => %{}
    }

    {:ok, workflow} = decode_with(["on", "workflow_dispatch", "inputs"], inputs)

    assert Workflow.read_inputs(workflow, %{"flag" => "true", "label" => 7}) ==
             {:ok, %{"flag" => true, "count" => 2, "label" => "7"}}

    assert Workflow.read_inputs(workflow, %{"flag" => false, "count" => "1.5"}) ==
             {:ok, %{"flag" => false, "count" => 1.5, "label" => nil}}

    assert Workflow.read_inputs(workflow, %{"flag" => "yes"}) == {:error, "flag is a boolean"}
    assert Workflow.read_inputs(workflow, %{"count" => "many"}) == {:error, "count is a number"}
    assert Workflow.read_inputs(workflow, %{"count" => []}) == {:error, "count is a number"}
    assert Workflow.read_inputs(workflow, %{"label" => %{}}) == {:error, "label is a string"}

    bad_default = put_in(inputs, ["count", "default"], "x")
    bad_options = put_in(inputs, ["flag", "options"], ["a"])

    assert decode_with(["on", "workflow_dispatch", "inputs"], bad_default) ==
             {:error, "inputs.count: the default doesn't fit: count is a number"}

    assert decode_with(["on", "workflow_dispatch", "inputs"], bad_options) ==
             {:error, "inputs.flag: only a choice has options"}
  end

  test "refuses ${{ }} in a script" do
    script = ~S(echo "${{ inputs.issue }}")

    assert {:error, "jobs.code.steps[0].run can't hold ${{ }}." <> _rest} =
             decode_with(["jobs", "code", "steps"], [%{"run" => script}])
  end

  test "refuses a run step in a job without runs-on" do
    assert decode_with(["jobs", "triage", "steps"], [%{"run" => "true"}]) ==
             {:error, "jobs.triage has a run step, so it needs runs-on"}
  end

  test "refuses needs that don't exist or wait on each other" do
    assert decode_with(["jobs", "code", "needs"], "deploy") ==
             {:error, "jobs.code needs deploy, which isn't a job"}

    assert {:error, "jobs code, review, triage can never start" <> _rest} =
             decode_with(["jobs", "triage", "needs"], "review")
  end

  test "refuses a send-back to a job that isn't needed" do
    assert decode_with(["jobs", "review", "send-back", "to"], "review") ==
             {:error, "jobs.review.send-back.to is review, which isn't a job that review needs"}
  end

  test "refuses unknown keys, contexts and schemas, with where they are" do
    assert decode_with(["jobs", "code", "runs_on"], "x") ==
             {:error, "jobs.code: runs_on isn't a setting here"}

    assert {:error, "jobs.code.if doesn't read: " <> _why} =
             decode_with(["jobs", "code", "if"], "steps.fix.outputs.x")

    assert {:error, "jobs.triage.steps[0].outputs isn't a map of names to JSON Schemas"} =
             decode_with(["jobs", "triage", "steps", Access.at(0), "outputs"], %{
               "x" => %{"type" => 1}
             })

    assert decode_with(["jobs", "triage", "steps", Access.at(0), "run"], "true") ==
             {:error, "jobs.triage.steps[0] has only one of run or uses or agent"}
  end

  test "reads a tool step, its arguments' expressions kept where they are" do
    step = %{
      "id" => "file",
      "uses" => "tool/github/create_issue",
      "agent" => "triager",
      "with" => %{
        "title" => "Fix ${{ needs.triage.outputs.summary }}",
        "labels" => ["bug", "${{ inputs.level }}"],
        "count" => 2,
        "owners" => "${{ fromJSON('[\"ana\"]') }}"
      }
    }

    assert {:ok, workflow} = decode_with(["jobs", "review", "steps"], [step])

    assert {:ok, %Job{steps: [%Step{action: %Call{} = call}]}} =
             Workflow.fetch_job(workflow, "review")

    assert %Call{tool: "github/create_issue", agent: "triager"} = call

    contexts = %{
      "needs" => %{"triage" => %{"outputs" => %{"summary" => "the login"}}},
      "inputs" => %{"level" => "high"}
    }

    assert %Template{} = call.with["title"]
    assert {:ok, "Fix the login"} = Template.evaluate(call.with["title"], contexts)
    assert {:ok, ["ana"]} = Template.evaluate(call.with["owners"], contexts)
    assert call.with["count"] == 2
    assert [_one, _two, _three, _four] = Call.templates(call)

    refuse = fn changes ->
      decode_with(["jobs", "review", "steps"], [Map.merge(step, changes)])
    end

    assert refuse.(%{"uses" => "github/create_issue"}) ==
             {:error,
              "jobs.review.steps[0]: uses names a tool in the form tool/NAME, such as tool/github/create_issue"}

    assert refuse.(%{"agent" => nil}) ==
             {:error,
              "jobs.review.steps[0]: a tool step names the agent whose tool it calls in agent: NAME"}

    assert refuse.(%{"prompt" => "Hi"}) ==
             {:error, "jobs.review.steps[0]: prompt isn't a setting here"}

    assert {:error, "jobs.review.steps[0].with.title doesn't read: " <> _why} =
             refuse.(%{"with" => %{"title" => "${{ nowhere.x }}"}})
  end

  test "an if reads the job's status, and runs only after success unless it says otherwise" do
    {:ok, %Workflow{} = workflow} = decode_with(["jobs", "code", "if"], "always()")
    {:ok, %Job{if: always}} = Workflow.fetch_job(workflow, "code")
    {:ok, %Job{if: default}} = Workflow.fetch_job(workflow, "review")

    assert Expression.checks_status?(always)
    assert Expression.checks_status?(default)
    assert Expression.true?(default, %{"job" => %{"status" => "success"}})
    refute Expression.true?(default, %{"job" => %{"status" => "failure"}})
  end
end
