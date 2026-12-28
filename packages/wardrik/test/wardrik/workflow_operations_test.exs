defmodule Wardrik.WorkflowOperationsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  alias Wardrik.Authorizer.Request
  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.Run

  @moduletag :tmp_dir

  @declared %{
    "jobs" => %{"hello" => %{"runs-on" => "box", "steps" => [%{"run" => "echo hello"}]}}
  }

  setup %{tmp_dir: root} = context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    decide = fn
      %Request{action: "runner.use", resource: {:runner, "locked"}} -> {:error, :forbidden}
      _request -> :ok
    end

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Authorizer, test: self(), decide: decide},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        discovery_interval_ms: 100,
        vault_keys: [Wardrik.Vault.generate_key()],
        key_source: {Wardrik.Test.Keys, []},
        workflows: [greet: @declared],
        runners: [
          box: {Wardrik.Runner.Local, root: Path.join(root, "machines")},
          locked: {Wardrik.Runner.Local, root: Path.join(root, "locked")}
        ]
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{wardrik: wardrik, scope: owner(wardrik), root: root}
  end

  defp workflow(command) do
    %{
      "on" => %{"workflow_dispatch" => %{"inputs" => %{"word" => %{"default" => "hi"}}}},
      "jobs" => %{
        "say" => %{
          "runs-on" => "box",
          "steps" => [%{"run" => command, "env" => %{"WORD" => "${{ inputs.word }}"}}]
        }
      }
    }
  end

  defp wait(context, id) do
    :ok = Engine.subscribe(context.wardrik, id)
    {:ok, run} = Engine.fetch(context.wardrik, id)

    if run.status == :running do
      receive do
        {Engine, %Run{id: ^id, status: status}} when status != :running -> :ok
      after
        10_000 -> flunk("the run didn't end")
      end
    end

    run!(context.scope, "workflow_runs.get", %{"owner" => "acme", "run" => id})
  end

  test "saves, reads, lists, checks and removes an owner's workflows", %{scope: scope} do
    fields = workflow("echo \"$WORD\"")
    input = %{"owner" => "acme", "name" => "say-it", "workflow" => fields}

    assert %{"name" => "say-it", "source" => "runtime", "workflow" => %{"name" => "say-it"}} =
             run!(scope, "workflows.put", input)

    assert {:ok, %Wardrik.WorkflowEntry{name: "say-it", source: :runtime}} =
             Wardrik.Workflows.get(scope, owner: "acme", name: "say-it")

    assert {:ok, [%Wardrik.WorkflowEntry{name: "say-it"}]} = Wardrik.Workflows.list(scope, "acme")

    assert {:ok, [%Wardrik.WorkflowEntry{name: "greet", source: :config}]} =
             Wardrik.Workflows.list(scope, "deployment")

    assert %{"valid" => true} = run!(scope, "workflows.check", input)

    broken = put_in(fields, ["jobs", "say", "needs"], "build")

    assert %{"valid" => false, "problem" => "The workflow doesn't read: " <> _why} =
             run!(scope, "workflows.check", %{input | "workflow" => broken})

    renamed = Map.put(fields, "name", "other")

    assert %{
             "valid" => false,
             "problem" => "The workflow's name is other, but it's saved as say-it." <> _fix
           } =
             run!(scope, "workflows.check", %{input | "workflow" => renamed})

    assert %{"name" => "say-it"} = run!(scope, "workflows.remove", Map.delete(input, "workflow"))

    assert :not_found =
             assert_refused(scope, "workflows.get", %{"owner" => "acme", "name" => "say-it"})

    assert %{"events" => events} = run!(scope, "audit.list", %{})

    assert [
             %{"type" => "wardrik.workflow.saved", "data" => %{"owner" => "acme"}},
             %{
               "type" => "wardrik.workflow.removed",
               "data" => %{"workflow" => %{"name" => "say-it"}}
             }
           ] = events
  end

  test "keeps the deployment's workflows to its configuration", %{scope: scope} do
    put = %{"owner" => "acme", "name" => "greet", "workflow" => @declared}
    assert :conflict = assert_refused(scope, "workflows.put", put)

    remove = %{"owner" => "deployment", "name" => "greet"}
    assert :invalid_request = assert_refused(scope, "workflows.remove", remove)

    assert %{"source" => "config", "workflow" => %{"name" => "greet"}} =
             run!(scope, "workflows.get", remove)
  end

  test "checks each secret a workflow reads, for the principal that needs it", context do
    fields = %{
      "on" => %{"webhook" => %{"secret" => "${HOOK_SECRET}"}},
      "jobs" => %{
        "say" => %{
          "runs-on" => "box",
          "env" => %{"A" => "${{ secrets.TOKEN }}", "B" => "${{ secrets.MISSING }}"},
          "steps" => [%{"run" => "echo hi"}]
        }
      }
    }

    run!(context.scope, "workflows.put", %{
      "owner" => "acme",
      "name" => "hooked",
      "workflow" => fields
    })

    input = %{"owner" => "acme", "name" => "hooked"}

    assert %{"secrets" => [hook, token, missing]} =
             run!(context.scope, "workflows.secrets", input)

    assert hook == %{
             "name" => "HOOK_SECRET",
             "use" => "webhook",
             "principal" => "acme",
             "found" => false
           }

    assert token == %{
             "name" => "TOKEN",
             "use" => "steps",
             "principal" => "acme/@maria",
             "found" => true
           }

    assert %{"name" => "MISSING", "found" => false} = missing

    run!(context.scope, "secrets.put", %{
      "owner" => "acme",
      "name" => "HOOK_SECRET",
      "purpose" => "signing_secret",
      "value" => "s3cret"
    })

    assert %{"secrets" => [%{"name" => "HOOK_SECRET", "found" => true} | _rest]} =
             run!(context.scope, "workflows.secrets", input)
  end

  test "runs a workflow, lists its runs and runs its failed jobs again", context do
    mark = Path.join(context.root, "mark")
    command = "if [ -f #{mark} ]; then echo \"$WORD\"; else touch #{mark}; exit 1; fi"
    saved = %{"owner" => "acme", "name" => "flaky", "workflow" => workflow(command)}
    run!(context.scope, "workflows.put", saved)

    started =
      run!(context.scope, "workflows.run", %{
        "owner" => "acme",
        "name" => "flaky",
        "inputs" => %{"word" => "again"}
      })

    assert %{
             "status" => "running",
             "title" => "flaky",
             "workflow" => "flaky",
             "principal" => "acme/@maria"
           } = started

    assert %{"status" => "failure", "jobs" => [%{"id" => "say", "status" => "failure"}]} =
             wait(context, started["id"])

    listed = run!(context.scope, "workflow_runs.list", %{"owner" => "acme", "name" => "flaky"})
    assert %{"runs" => [%{"id" => id, "status" => "failure"} = summary]} = listed
    refute Map.has_key?(summary, "jobs")

    rerun = run!(context.scope, "workflow_runs.rerun", %{"owner" => "acme", "run" => id})
    assert %{"status" => "running"} = rerun

    assert %{
             "status" => "success",
             "jobs" => [%{"attempt" => 2, "steps" => [%{"log" => "again\n"}]}]
           } =
             wait(context, id)

    assert {:ok, %Wardrik.WorkflowRun{status: :success, workflow: "flaky"}} =
             Wardrik.WorkflowRuns.get(context.scope, owner: "acme", run: id)

    assert :not_found =
             assert_refused(context.scope, "workflow_runs.get", %{
               "owner" => "globex",
               "run" => id
             })
  end

  test "titles each run with what the workflow's run-name writes as the run starts", context do
    fields =
      "echo \"$WORD\""
      |> workflow()
      |> Map.put("run-name", "Say ${{ inputs.word }}")

    run!(context.scope, "workflows.put", %{
      "owner" => "acme",
      "name" => "say",
      "workflow" => fields
    })

    started =
      run!(context.scope, "workflows.run", %{
        "owner" => "acme",
        "name" => "say",
        "inputs" => %{"word" => "hello"}
      })

    assert %{"title" => "Say hello"} = started
    assert %{"title" => "Say hello"} = wait(context, started["id"])

    listed = run!(context.scope, "workflow_runs.list", %{"owner" => "acme", "name" => "say"})
    assert %{"runs" => [%{"title" => "Say hello"}]} = listed

    {:ok, run} = Engine.fetch(context.wardrik, started["id"])

    older =
      run
      |> Wardrik.Workflows.Records.dump()
      |> Map.delete("title")

    assert {:ok, %Run{title: "say"}} = Wardrik.Workflows.Records.load(1, older)

    empty = Map.put(fields, "run-name", "${{ inputs.missing }}")

    run!(context.scope, "workflows.put", %{
      "owner" => "acme",
      "name" => "say",
      "workflow" => empty
    })

    assert :invalid_request =
             assert_refused(context.scope, "workflows.run", %{"owner" => "acme", "name" => "say"})
  end

  test "gives each job its needs, its send-back and what sent it back", context do
    count = "n=$(cat count 2>/dev/null || echo 0); echo $((n + 1)) > count"
    check = "if [ \"$(cat count)\" -lt 2 ]; then echo again=yes; else echo again=no; fi"

    workflow = %{
      "jobs" => %{
        "make" => %{"runs-on" => "box", "steps" => [%{"run" => count}]},
        "check" => %{
          "name" => "Check the count",
          "needs" => "make",
          "runs-on" => "box",
          "steps" => [%{"id" => "c", "run" => check <> " >> \"$WARDRIK_OUTPUT\""}],
          "send-back" => %{"to" => "make", "if" => "${{ steps.c.outputs.again == 'yes' }}"}
        }
      }
    }

    saved =
      run!(context.scope, "workflows.put", %{
        "owner" => "acme",
        "name" => "loop",
        "workflow" => workflow
      })

    assert [
             %{
               "id" => "make",
               "needs" => [],
               "if" => "success()",
               "send_back" => nil,
               "steps" => [%{"id" => "step-1"}]
             },
             %{
               "id" => "check",
               "name" => "Check the count",
               "needs" => ["make"],
               "send_back" => %{"to" => "make", "max_iterations" => 3},
               "steps" => [%{"id" => "c"}]
             }
           ] = saved["jobs"]

    started = run!(context.scope, "workflows.run", %{"owner" => "acme", "name" => "loop"})

    assert %{"status" => "success", "jobs" => [make, check]} = wait(context, started["id"])

    assert %{
             "id" => "make",
             "name" => "make",
             "needs" => [],
             "if" => "success()",
             "attempt" => 2,
             "send_back" => nil,
             "sent_back" => %{"from" => "check", "iteration" => 2}
           } = make

    assert %{
             "name" => "Check the count",
             "needs" => ["make"],
             "send_back" => %{"to" => "make", "max_iterations" => 3},
             "sent_back" => nil
           } = check

    stats = run!(context.scope, "workflow_runs.stats", %{"owner" => "acme", "name" => "loop"})

    assert %{"jobs" => [%{"id" => "make", "sent_back" => 1, "iterations" => %{"p50" => 2}}, _]} =
             stats
  end

  test "says how the runs of a workflow went, job by job and step by step", context do
    mark = Path.join(context.root, "ran")
    command = "if [ -f #{mark} ]; then echo \"$WORD\"; else touch #{mark}; exit 1; fi"
    saved = %{"owner" => "acme", "name" => "flaky", "workflow" => workflow(command)}
    run!(context.scope, "workflows.put", saved)
    input = %{"owner" => "acme", "name" => "flaky"}

    assert %{"runs" => 0, "duration_ms" => nil, "jobs" => []} =
             run!(context.scope, "workflow_runs.stats", input)

    for _run <- 1..2 do
      %{"id" => id} = run!(context.scope, "workflows.run", input)
      wait(context, id)
    end

    assert %{
             "workflow" => "flaky",
             "runs" => 2,
             "success" => 1,
             "duration_ms" => %{"p50" => run_p50, "p95" => run_p95},
             "jobs" => [job]
           } = run!(context.scope, "workflow_runs.stats", input)

    assert run_p50 <= run_p95

    assert %{
             "id" => "say",
             "runs" => 2,
             "success" => 1,
             "duration_ms" => %{"p50" => _job_p50},
             "sent_back" => 0,
             "iterations" => %{"p50" => 1, "p95" => 1},
             "steps" => [
               %{"id" => "step-1", "runs" => 2, "success" => 1, "usage" => nil} = step
             ]
           } = job

    assert %{"duration_ms" => %{"p50" => _step_p50, "p95" => _step_p95}} = step

    globex = %{"owner" => "globex", "name" => "flaky"}
    assert %{"runs" => 0} = run!(context.scope, "workflow_runs.stats", globex)
  end

  test "streams a run as it is, then each time it changes", context do
    run!(context.scope, "workflows.put", %{
      "owner" => "acme",
      "name" => "slow",
      "workflow" => workflow("sleep 0.3; echo \"$WORD\"")
    })

    %{"id" => id} = run!(context.scope, "workflows.run", %{"owner" => "acme", "name" => "slow"})
    input = %{"owner" => "acme", "run" => id}
    assert {:ok, stream} = Wardrik.stream(context.scope, "workflow_runs.get", input)

    runs =
      stream
      |> Stream.map(&elem(&1, 0))
      |> Enum.reduce_while([], fn run, seen ->
        if run["status"] == "running", do: {:cont, [run | seen]}, else: {:halt, [run | seen]}
      end)

    assert [%{"status" => "success", "jobs" => [%{"steps" => [%{"log" => "hi\n"}]}]} | earlier] =
             runs

    assert [%{"status" => "running"} | _rest] = Enum.reverse(earlier)

    other = %{"owner" => "globex", "run" => id}

    assert {:error, %Wardrik.Error{type: :not_found}} =
             Wardrik.stream(context.scope, "workflow_runs.get", other)
  end

  test "starts a run for each request to a workflow's webhook that verifies", context do
    secret = %{
      "owner" => "acme",
      "name" => "HOOK",
      "value" => "s3cret",
      "purpose" => "signing_secret"
    }

    run!(context.scope, "secrets.put", secret)

    fields =
      %{
        "on" => %{"webhook" => %{"secret" => "${HOOK}", "when" => "event.action == 'opened'"}},
        "jobs" => %{
          "say" => %{
            "runs-on" => "box",
            "steps" => [
              %{"run" => "echo \"$ISSUE\"", "env" => %{"ISSUE" => "${{ event.issue }}"}}
            ]
          }
        }
      }

    put = %{"owner" => "acme", "name" => "hooked", "workflow" => fields}
    assert %{"saved_by" => "acme/@maria"} = run!(context.scope, "workflows.put", put)

    hook = %{"owner" => "acme", "name" => "hooked"}
    signed = %{"authorization" => "Bearer s3cret"}

    deliver = fn body, headers ->
      request = Map.merge(hook, %{"body" => body, "headers" => headers})
      Wardrik.run(context.scope, "workflows.deliver", request)
    end

    assert {:error, %Wardrik.Error{type: :not_found}} = deliver.(~s({"action":"opened"}), %{})
    assert {:ok, nil} = deliver.(~s({"action":"closed"}), signed)

    assert %{"runs" => []} = run!(context.scope, "workflow_runs.list", hook)

    body = ~s({"action":"opened","issue":42})
    assert {:ok, nil} = deliver.(body, signed)
    assert {:ok, nil} = deliver.(body, signed)

    assert %{"runs" => [%{"id" => id, "trigger" => "webhook", "principal" => "acme/@maria"}]} =
             run!(context.scope, "workflow_runs.list", hook)

    assert %{"status" => "success", "event" => %{"issue" => 42}, "jobs" => [say]} =
             wait(context, id)

    assert [%{"log" => "42\n"}] = say["steps"]

    run!(context.scope, "workflows.remove", hook)

    assert {:error, %Wardrik.Error{type: :not_found}} = deliver.(body, signed)
  end

  test "sets up a workflow's schedules, and starts runs on them", context do
    fields = %{
      "on" => %{
        "schedule" => [%{"cron" => "0 9 * * 1-5", "timezone" => "Europe/Paris"}],
        "workflow_dispatch" => %{"inputs" => %{"word" => %{"required" => true}}}
      },
      "jobs" => %{"say" => %{"runs-on" => "box", "steps" => [%{"run" => "echo hi"}]}}
    }

    input = %{"owner" => "acme", "name" => "nightly", "workflow" => fields}

    assert %{"valid" => false, "problem" => problem} =
             run!(context.scope, "workflows.check", input)

    assert problem =~ "on.workflow_dispatch.inputs.word: a required input needs a default"

    fields = put_in(fields, ["on", "workflow_dispatch", "inputs", "word", "default"], "hi")
    run!(context.scope, "workflows.put", %{input | "workflow" => fields})
    wardrik = Wardrik.Instance.fetch!(context.wardrik)
    triggers = Engine.triggers(wardrik)

    assert [{%{name: "schedule-1", timezone: "Europe/Paris"}, %DateTime{}}] =
             Wardrik.Triggers.list(triggers, "acme:nightly")

    {:ok, run} =
      Wardrik.Operations.Workflows.start_triggered(
        wardrik,
        "acme:nightly",
        "schedule-1",
        nil
      )

    assert %{"event" => %{"schedule" => "0 9 * * 1-5"}, "trigger" => "schedule-1"} =
             wait(context, run.id)

    bad = put_in(fields, ["on", "schedule"], [%{"cron" => "soon"}])

    assert %{"valid" => false, "problem" => "The workflow doesn't read: on.schedule[0]: " <> _why} =
             run!(context.scope, "workflows.check", %{input | "workflow" => bad})

    run!(context.scope, "workflows.remove", %{"owner" => "acme", "name" => "nightly"})
    assert [] = Wardrik.Triggers.list(triggers, "acme:nightly")
  end

  test "cancels a run", context do
    run!(context.scope, "workflows.put", %{
      "owner" => "acme",
      "name" => "slow",
      "workflow" => workflow("sleep 5")
    })

    %{"id" => id} = run!(context.scope, "workflows.run", %{"owner" => "acme", "name" => "slow"})

    assert %{"status" => "cancelled"} =
             run!(context.scope, "workflow_runs.cancel", %{"owner" => "acme", "run" => id})
  end

  test "runs a job on a runner only when runner.use allows it", context do
    locked = put_in(workflow("echo hi"), ["jobs", "say", "runs-on"], "locked")

    run!(context.scope, "workflows.put", %{
      "owner" => "acme",
      "name" => "locked",
      "workflow" => locked
    })

    assert {:error,
            %Wardrik.Error{type: :forbidden, message: "You may not use the runner locked."}} =
             Wardrik.run(context.scope, "workflows.run", %{"owner" => "acme", "name" => "locked"})

    assert_received {:authorize, %Request{action: "runner.use", resource: {:runner, "locked"}}}
  end
end
