defmodule Wardrik.WorkflowsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Workflows.ConcurrencyGroup
  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.JobRun
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun

  @moduletag :tmp_dir

  defmodule Keys do
    @behaviour Wardrik.Keys

    @impl true
    def fetch(%Wardrik.Keys.Request{name: "TOKEN"}, _opts), do: {:ok, "s3cret-value"}
    def fetch(_request, _opts), do: {:error, :not_found}
  end

  defmodule Names do
    @behaviour Wardrik.AgentDirectory

    @impl true
    def find(%Wardrik.AgentDirectory.Request{owner: owner, name: name}, owners) do
      case owners do
        %{^owner => %{^name => id}} -> {:ok, id}
        _owners -> :error
      end
    end
  end

  setup %{tmp_dir: root} = context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        endpoints: endpoints,
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        key_source: {Keys, []},
        discovery_interval_ms: 100,
        runners: [box: {Wardrik.Runner.Local, root: Path.join(root, "machines")}]
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{wardrik: wardrik, scope: owner(wardrik), root: root, fake: fake}
  end

  defp start(context, fields, opts \\ []) do
    {:ok, %Run{id: id}} = Engine.start(context.scope, fields, opts)
    :ok = Engine.subscribe(context.wardrik, id)
    {:ok, run} = Engine.fetch(context.wardrik, id)
    if run.status == :running, do: wait(id), else: run
  end

  defp wait(id) do
    receive do
      {Engine, %Run{id: ^id, status: status} = run} when status != :running -> run
    after
      10_000 -> flunk("the run didn't end")
    end
  end

  defp step(%Run{} = run, job, id), do: Enum.find(run.jobs[job].steps, &(&1.id == id))

  test "runs jobs after the jobs they need, passing outputs and sharing a machine", context do
    fields = %{
      "name" => "build",
      "on" => %{"workflow_dispatch" => %{"inputs" => %{"greeting" => %{"default" => "hello"}}}},
      "jobs" => %{
        "make" => %{
          "runs-on" => "box",
          "outputs" => %{"word" => "${{ steps.write.outputs.word }}"},
          "steps" => [
            %{
              "id" => "write",
              "run" =>
                "echo \"$GREETING\" > note.txt\necho \"word=$GREETING world\" >> \"$WARDRIK_OUTPUT\"",
              "env" => %{"GREETING" => "${{ inputs.greeting }}"}
            }
          ]
        },
        "check" => %{
          "needs" => "make",
          "runs-on" => "box",
          "steps" => [
            %{
              "id" => "read",
              "run" => "cat note.txt\necho \"$WORD\"",
              "env" => %{"WORD" => "${{ needs.make.outputs.word }}"}
            }
          ]
        },
        "never" => %{
          "needs" => "make",
          "if" => "needs.make.outputs.word == 'nope'",
          "runs-on" => "box",
          "steps" => [%{"run" => "exit 1"}]
        }
      }
    }

    run = start(context, fields, inputs: %{"greeting" => "hi"})

    assert %Run{status: :success} = run
    assert %JobRun{status: :success, outputs: %{"word" => "hi world"}} = run.jobs["make"]
    assert %StepRun{outcome: :success, log: "hi\nhi world\n"} = step(run, "check", "read")
    assert %JobRun{status: :skipped} = run.jobs["never"]
    machine = Path.join([context.root, "machines", run.id <> "-box"])
    refute File.exists?(machine)
  end

  test "skips what follows a failure, unless it runs always, and lets a failure pass", context do
    fields = %{
      "name" => "fails",
      "jobs" => %{
        "test" => %{
          "runs-on" => "box",
          "steps" => [
            %{"id" => "flaky", "run" => "exit 3", "continue-on-error" => true},
            %{"id" => "broken", "run" => "echo broken; exit 1"},
            %{"id" => "after", "run" => "echo never"},
            %{
              "id" => "report",
              "if" => "always()",
              "run" => "echo \"$STATUS\"",
              "env" => %{"STATUS" => "${{ job.status }}"}
            }
          ]
        },
        "deploy" => %{"needs" => "test", "runs-on" => "box", "steps" => [%{"run" => "true"}]},
        "notify" => %{
          "needs" => "test",
          "if" => "failure()",
          "runs-on" => "box",
          "steps" => [%{"run" => "echo told"}]
        }
      }
    }

    run = start(context, fields)

    assert %Run{status: :failure} = run
    assert %StepRun{outcome: :failure, conclusion: :success} = step(run, "test", "flaky")
    assert %StepRun{outcome: :failure, log: "broken\n" <> _status} = step(run, "test", "broken")
    assert %StepRun{outcome: :skipped} = step(run, "test", "after")
    assert %StepRun{outcome: :success, log: "failure\n"} = step(run, "test", "report")
    assert %JobRun{status: :skipped} = run.jobs["deploy"]
    assert %JobRun{status: :success} = run.jobs["notify"]
  end

  test "runs failed jobs again, keeping the jobs that succeeded", context do
    mark = Path.join(context.root, "fixed")
    count = Path.join(context.root, "count")

    fields = %{
      "name" => "retry",
      "env" => %{"MARK" => mark, "COUNT" => count},
      "jobs" => %{
        "first" => %{"runs-on" => "box", "steps" => [%{"run" => "echo once >> \"$COUNT\""}]},
        "second" => %{
          "needs" => "first",
          "runs-on" => "box",
          "steps" => [%{"run" => "test -f \"$MARK\""}]
        }
      }
    }

    run = start(context, fields)
    assert %Run{status: :failure} = run

    File.touch!(mark)
    {:ok, %Run{status: :running}} = Engine.rerun(context.wardrik, run.id)
    again = wait(run.id)

    assert %Run{status: :success} = again
    assert %JobRun{attempt: 2, status: :success} = again.jobs["second"]
    assert %JobRun{attempt: 1} = again.jobs["first"]
    assert File.read!(count) == "once\n"

    assert {:error, %Wardrik.Error{message: "No job of the run " <> _rest}} =
             Engine.rerun(context.wardrik, run.id)
  end

  test "gives steps secrets, and hides them in what steps print", context do
    fields = %{
      "name" => "secret",
      "jobs" => %{
        "use" => %{
          "runs-on" => "box",
          "steps" => [
            %{
              "id" => "print",
              "run" =>
                "echo \"token $TOKEN\"\necho \"leak=$TOKEN\" >> \"$WARDRIK_OUTPUT\"\necho \"ok=yes\" >> \"$WARDRIK_OUTPUT\"",
              "env" => %{"TOKEN" => "${{ secrets.TOKEN }}"}
            }
          ]
        }
      }
    }

    run = start(context, fields)

    assert %StepRun{outcome: :success, outputs: %{"ok" => "yes"} = outputs, log: log} =
             step(run, "use", "print")

    refute Map.has_key?(outputs, "leak")
    assert log =~ "token ***"
    refute log =~ "s3cret"

    missing =
      put_in(
        fields,
        ["jobs", "use", "steps", Access.at(0), "env", "TOKEN"],
        "${{ secrets.NOPE }}"
      )

    failed = start(context, missing)

    assert %JobRun{status: :failure, error: "There's no secret NOPE." <> _rest} =
             failed.jobs["use"]
  end

  test "refuses a workflow that names a runner there isn't, or reads badly", context do
    fields = %{
      "name" => "x",
      "jobs" => %{"a" => %{"runs-on" => "cloud", "steps" => [%{"run" => "true"}]}}
    }

    assert {:error, %Wardrik.Error{message: "There's no runner cloud. The runners are box."}} =
             Engine.start(context.scope, fields)

    assert {:error, %Wardrik.Error{message: "a workflow needs jobs" <> _rest}} =
             Engine.start(context.scope, %{"name" => "x"})
  end

  test "cancels a run, and carries on a run whose server crashed", context do
    fields = %{
      "name" => "slow",
      "jobs" => %{"wait" => %{"runs-on" => "box", "steps" => [%{"run" => "sleep 30"}]}}
    }

    {:ok, %Run{id: id}} = Engine.start(context.scope, fields)
    :ok = Engine.subscribe(context.wardrik, id)
    assert {:ok, %Run{status: :cancelled}} = Engine.cancel(context.wardrik, id)

    assert {:ok, %Run{jobs: %{"wait" => %JobRun{status: :cancelled}}}} =
             Engine.fetch(context.wardrik, id)

    go = Path.join(context.root, "go")

    quick = %{
      "name" => "quick",
      "env" => %{"GO" => go},
      "jobs" => %{
        "wait" => %{
          "runs-on" => "box",
          "steps" => [%{"run" => "while [ ! -f \"$GO\" ]; do sleep 0.05; done"}]
        }
      }
    }

    servers = Engine.servers(context.wardrik)
    {:ok, %Run{id: crashed}} = Engine.start(context.scope, quick)
    :ok = Engine.subscribe(context.wardrik, crashed)
    {:ok, %Run{id: other}} = Engine.start(context.scope, quick)
    :ok = Engine.subscribe(context.wardrik, other)
    {server, _meta} = DurableServer.Supervisor.lookup(servers, crashed)
    :ok = Group.monitor(servers, crashed)

    Process.exit(server, :kill)
    server = wait_started(crashed, server)

    for _crash <- 1..3, {found, _meta} <- [DurableServer.Supervisor.lookup(servers, crashed)] do
      ref = Process.monitor(found)
      Process.exit(found, :kill)
      assert_receive {:DOWN, ^ref, :process, ^found, _reason}
    end

    refute Process.alive?(server)
    :ok = Group.demonitor(servers, crashed)

    stop_supervised!(Wardrik)
    start_supervised!({Wardrik, context.wardrik})
    :ok = Engine.subscribe(context.wardrik, crashed)
    :ok = Engine.subscribe(context.wardrik, other)
    File.touch!(go)

    assert %Run{status: :success} = wait(crashed)
    assert %Run{status: :success} = wait(other)
  end

  defp wait_started(key, old) do
    receive do
      {:group, events, _info} -> find_new_server(events, key, old) || wait_started(key, old)
    after
      15_000 -> flunk("the run's server didn't start again")
    end
  end

  defp find_new_server(events, key, old) do
    Enum.find_value(events, fn
      %Group.Event{type: :registered, key: ^key, pid: pid} when pid != old -> pid
      _event -> nil
    end)
  end

  test "carries a run on after a restart, from the step it was in", context do
    count = Path.join(context.root, "count")
    go = Path.join(context.root, "go")

    fields = %{
      "name" => "durable",
      "env" => %{"COUNT" => count, "GO" => go},
      "jobs" => %{
        "work" => %{
          "runs-on" => "box",
          "steps" => [
            %{"id" => "once", "run" => "echo once >> \"$COUNT\""},
            %{"id" => "wait", "run" => "while [ ! -f \"$GO\" ]; do sleep 0.05; done"}
          ]
        }
      }
    }

    {:ok, %Run{id: id}} = Engine.start(context.scope, fields)
    :ok = Engine.subscribe(context.wardrik, id)

    receive do
      {Engine, %Run{id: ^id, jobs: %{"work" => %JobRun{steps: [_once]}}}} -> :ok
    after
      5_000 -> flunk("the first step didn't end")
    end

    stop_supervised!(Wardrik)
    start_supervised!({Wardrik, context.wardrik})
    :ok = Engine.subscribe(context.wardrik, id)
    File.touch!(go)

    assert %Run{status: :success} = wait(id)
    assert File.read!(count) == "once\n"
  end

  test "asks an agent in a conversation of the step's own, and keeps its reply", context do
    definition = %{"agent" => "acme/reviewer", "model" => "anthropic:claude-haiku-4-5"}
    run!(context.scope, "agent.define", definition)
    test = self()

    Wardrik.Testing.Model.answer(context.fake, fn request ->
      send(test, {:asked, Wardrik.Testing.Model.messages(request)})
      %{answer("Looks good.") | usage: %{input_tokens: 120, output_tokens: 8}}
    end)

    fields = %{
      "name" => "review",
      "on" => %{"workflow_dispatch" => %{"inputs" => %{"change" => %{"required" => true}}}},
      "jobs" => %{
        "review" => %{
          "outputs" => %{"said" => "${{ steps.ask.outputs.text }}"},
          "steps" => [
            %{
              "id" => "ask",
              "agent" => "acme/reviewer",
              "prompt" => "Review change ${{ inputs.change }}."
            }
          ]
        }
      }
    }

    run = start(context, fields, inputs: %{"change" => "42"})

    assert %Run{status: :success} = run
    assert %JobRun{outputs: %{"said" => "Looks good."}, steps: [step]} = run.jobs["review"]
    assert %{"input_tokens" => 120, "output_tokens" => 8, "micro_usd" => _cost} = step.usage
    assert DateTime.compare(step.started_at, step.finished_at) in [:lt, :eq]
    assert_received {:asked, [%{role: :system}, %{content: content}]}
    assert Enum.map_join(content, & &1.text) =~ "Review change 42."

    hooked = start(context, fields, inputs: %{"change" => "43"}, trigger: "webhook")
    conversation = "workflow.#{hooked.id}.review.1.0"
    wardrik = Wardrik.Instance.fetch!(context.wardrik)

    assert [%{metadata: %{labels: ["outside"]}} | _rest] =
             wardrik
             |> Wardrik.Operations.Running.whereis({"acme/reviewer", conversation})
             |> WardrikCore.history()
  end

  test "calls an agent's tool as its policy decides, waiting on a person when no rule allows it",
       context do
    policy = %{"allow" => ["write_file"], "deny" => %{"delete_file" => "Notes are kept."}}

    definition = %{
      "agent" => "acme/clerk",
      "model" => "anthropic:claude-haiku-4-5",
      "tools" => ["files"],
      "policy" => policy
    }

    run!(context.scope, "agent.define", definition)

    calls = [
      %{
        "id" => "write",
        "uses" => "tool/write_file",
        "agent" => "acme/clerk",
        "with" => %{"path" => "notes.md", "content" => "Run ${{ run.id }}"}
      },
      %{
        "id" => "read",
        "uses" => "tool/read_file",
        "agent" => "acme/clerk",
        "with" => %{"path" => "notes.md"}
      }
    ]

    fields = %{
      "name" => "notes",
      "jobs" => %{
        "note" => %{
          "outputs" => %{"read" => "${{ steps.read.outputs.result }}"},
          "steps" => calls
        }
      }
    }

    {:ok, %Run{id: id}} = Engine.start(context.scope, fields)
    :ok = Engine.subscribe(context.wardrik, id)
    asked = %{"agent" => "acme/clerk", "conversation" => "workflow.#{id}.note.1.1"}
    wait_for_interrupt(context.wardrik, asked)

    assert %{"interrupts" => [%{"id" => interrupt}]} = run!(context.scope, "agent.read", asked)
    run!(context.scope, "agent.approve", Map.put(asked, "interrupt", interrupt))

    assert %Run{status: :success} = run = wait(id)
    assert run.jobs["note"].outputs["read"] =~ "Run #{id}"
    assert %StepRun{outputs: %{"result" => _written}} = step(run, "note", "write")

    deleting = %{
      "id" => "delete",
      "uses" => "tool/delete_file",
      "agent" => "acme/clerk",
      "with" => %{"path" => "notes.md"}
    }

    refused = start(context, %{fields | "jobs" => %{"note" => %{"steps" => [deleting]}}})
    assert %Run{status: :failure} = refused

    assert step(refused, "note", "delete").log =~
             "The call to delete_file was refused: Notes are kept."
  end

  defp wait_for_interrupt(wardrik, %{"agent" => agent, "conversation" => conversation}) do
    events =
      wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.events()

    {:ok, stream} =
      Wardrik.EventLog.stream(events, [{agent, conversation}], types: ["wardrik.run.interrupted"])

    waiter = Task.async(fn -> Enum.take(stream, 1) end)
    assert [_interrupted] = Task.await(waiter, 10_000)
  end

  describe "concurrency" do
    defp write_deploy(context, concurrency) do
      %{
        "name" => "deploy",
        "on" => %{"workflow_dispatch" => %{"inputs" => %{"env" => %{"default" => "prod"}}}},
        "concurrency" => concurrency,
        "jobs" => %{
          "deploy" => %{
            "runs-on" => "box",
            "steps" => [
              %{
                "run" => "while [ ! -f \"$GATE\" ]; do sleep 0.05; done",
                "env" => %{"GATE" => Path.join(context.root, "gate-${{ run.id }}")}
              }
            ]
          }
        }
      }
    end

    defp start_one(context, fields, inputs \\ %{}) do
      {:ok, %Run{id: id} = run} = Engine.start(context.scope, fields, inputs: inputs)
      :ok = Engine.subscribe(context.wardrik, id)
      run
    end

    defp open_gate(context, %Run{id: id}) do
      context.root
      |> Path.join("gate-#{id}")
      |> File.write!("")
    end

    defp status(context, %Run{id: id}) do
      {:ok, %Run{status: status}} = Engine.fetch(context.wardrik, id)
      status
    end

    test "runs one run of a group at a time, the newest waiting in place of older ones",
         context do
      fields = write_deploy(context, "deploy-${{ inputs.env }}")

      first = start_one(context, fields)
      assert first.status == :running
      assert first.group == "deploy-prod"

      second = start_one(context, fields)
      assert second.status == :pending
      third = start_one(context, fields)
      assert third.status == :pending

      assert %Run{status: :cancelled} = wait(second.id)
      assert status(context, first) == :running

      staging = start_one(context, fields, %{"env" => "staging"})
      assert staging.status == :running
      open_gate(context, staging)
      assert %Run{status: :success} = wait(staging.id)

      open_gate(context, first)
      assert %Run{status: :success} = wait(first.id)
      assert_receive {Engine, %Run{id: id, status: :running}} when id == third.id, 5_000

      open_gate(context, third)
      assert %Run{status: :success} = wait(third.id)
    end

    test "cancels the run in progress with cancel-in-progress", context do
      fields = write_deploy(context, %{"group" => "deploy", "cancel-in-progress" => true})

      first = start_one(context, fields)
      second = start_one(context, fields)
      assert second.status == :running
      assert %Run{status: :cancelled} = wait(first.id)

      open_gate(context, second)
      assert %Run{status: :success} = wait(second.id)
    end

    test "a pending run cancelled by hand leaves its group as it was", context do
      fields = write_deploy(context, "deploy")
      first = start_one(context, fields)
      second = start_one(context, fields)

      assert {:ok, %Run{status: :cancelled}} = Engine.cancel(context.wardrik, second.id)
      assert status(context, first) == :running

      open_gate(context, first)
      assert %Run{status: :success} = wait(first.id)
    end

    test "starts a pending run after a restart, once the run before it ends", context do
      fields = write_deploy(context, "deploy")
      first = start_one(context, fields)
      second = start_one(context, fields)
      assert second.status == :pending

      stop_supervised!(Wardrik)
      start_supervised!({Wardrik, context.wardrik})
      :ok = Engine.subscribe(context.wardrik, first.id)
      :ok = Engine.subscribe(context.wardrik, second.id)
      assert status(context, second) == :pending

      open_gate(context, first)
      assert %Run{status: :success} = wait(first.id)
      open_gate(context, second)
      assert %Run{status: :success} = wait(second.id)
    end

    test "a group's process that crashes comes back, and still starts the pending run", context do
      fields = write_deploy(context, "deploy")
      first = start_one(context, fields)
      second = start_one(context, fields)
      wardrik = Wardrik.Instance.fetch!(context.wardrik)
      servers = Engine.servers(wardrik)
      key = ConcurrencyGroup.key("deployment", "deploy")
      child = {ConcurrencyGroup, key: key, initial_state: %{owner: "deployment", group: "deploy"}}

      for _kill <- 1..4 do
        {:ok, {pid, _meta}} = DurableServer.Supervisor.ensure_started_child(servers, child)
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
      end

      open_gate(context, first)
      assert %Run{status: :success} = wait(first.id)
      open_gate(context, second)
      assert %Run{status: :success} = wait(second.id)
    end

    test "refuses a group that doesn't read" do
      assert {:error, "concurrency.group doesn't read: " <> _why} =
               Wardrik.Workflow.decode(%{
                 "name" => "x",
                 "concurrency" => "${{ secrets.X }}",
                 "jobs" => %{"a" => %{"steps" => [%{"agent" => "a", "prompt" => "hi"}]}}
               })

      assert {:error, "concurrency: queue isn't a setting here"} =
               Wardrik.Workflow.decode(%{
                 "name" => "x",
                 "concurrency" => %{"group" => "g", "queue" => 2},
                 "jobs" => %{"a" => %{"steps" => [%{"agent" => "a", "prompt" => "hi"}]}}
               })
    end
  end

  test "finds a step's agent by the name the run's owner gave it", context do
    definition = %{"agent" => "acme/reviewer", "model" => "anthropic:claude-haiku-4-5"}
    run!(context.scope, "agent.define", definition)
    Wardrik.Testing.Model.answer(context.fake, fn _request -> answer("Named.") end)
    stop_supervised!(Wardrik)
    names = %{"deployment" => %{"reviewer" => "acme/reviewer"}}
    start_supervised!({Wardrik, %{context.wardrik | directory: {Names, names}}})

    fields = fn agent ->
      step = %{"id" => "ask", "agent" => agent, "prompt" => "Hi"}
      %{"name" => "named", "jobs" => %{"review" => %{"steps" => [step]}}}
    end

    run = start(context, fields.("reviewer"))
    assert %Run{status: :success} = run
    assert %StepRun{outputs: %{"text" => "Named."}} = step(run, "review", "ask")

    run = start(context, fields.("writer"))
    assert %Run{status: :failure} = run
    assert step(run, "review", "ask").log =~ "deployment has no agent called writer."
  end

  test "takes typed outputs from workflow_result, letting the agent fix a refused call",
       context do
    definition = %{"agent" => "acme/reviewer", "model" => "anthropic:claude-haiku-4-5"}
    run!(context.scope, "agent.define", definition)
    {:ok, turns} = Agent.start_link(fn -> 0 end)
    test = self()

    Wardrik.Testing.Model.answer(context.fake, fn request ->
      turn = Agent.get_and_update(turns, &{&1, &1 + 1})
      send(test, {:turn, turn, Wardrik.Testing.Model.messages(request)})

      case turn do
        0 ->
          calling([call("c1", "workflow_result", %{"verdict" => "maybe"})])

        1 ->
          calling([
            call("c2", "workflow_result", %{"verdict" => "changes", "notes" => "Add a test."})
          ])

        _done ->
          answer("Reviewed.")
      end
    end)

    fields = %{
      "name" => "typed",
      "jobs" => %{
        "review" => %{
          "outputs" => %{"verdict" => "${{ steps.ask.outputs.verdict }}"},
          "steps" => [
            %{
              "id" => "ask",
              "agent" => "acme/reviewer",
              "prompt" => "Review it.",
              "outputs" => %{
                "verdict" => %{"type" => "string", "enum" => ["approve", "changes"]},
                "notes" => %{"type" => "string"}
              }
            }
          ]
        },
        "fix" => %{
          "needs" => "review",
          "if" => "needs.review.outputs.verdict == 'changes'",
          "runs-on" => "box",
          "steps" => [%{"run" => "echo fixing"}]
        }
      }
    }

    run = start(context, fields)

    assert %Run{status: :success} = run

    assert %StepRun{
             outputs: %{"verdict" => "changes", "notes" => "Add a test."},
             log: "Reviewed."
           } =
             step(run, "review", "ask")

    assert %JobRun{status: :success} = run.jobs["fix"]
    assert_received {:turn, 1, messages}
    %{role: :tool, content: refusal} = List.last(messages)
    assert Enum.map_join(refusal, & &1.text) =~ "verdict"
  end

  test "fails an agent step whose agent answers without its outputs", context do
    definition = %{"agent" => "acme/reviewer", "model" => "anthropic:claude-haiku-4-5"}
    run!(context.scope, "agent.define", definition)
    Wardrik.Testing.Model.answer(context.fake, fn _request -> answer("Looks fine.") end)

    fields = %{
      "name" => "untyped",
      "jobs" => %{
        "review" => %{
          "steps" => [
            %{
              "id" => "ask",
              "agent" => "acme/reviewer",
              "prompt" => "Review it.",
              "outputs" => %{"verdict" => %{"type" => "string"}}
            }
          ]
        }
      }
    }

    run = start(context, fields)

    assert %Run{status: :failure} = run
    assert %StepRun{outcome: :failure, log: log} = step(run, "review", "ask")
    assert log =~ "The agent answered without giving the step's outputs."
  end

  defp loop(context, most) do
    %{
      "name" => "loop",
      "env" => %{"COUNT" => Path.join(context.root, "count")},
      "jobs" => %{
        "code" => %{
          "runs-on" => "box",
          "outputs" => %{"heard" => "${{ steps.write.outputs.heard }}"},
          "steps" => [
            %{
              "id" => "write",
              "run" => """
              n=$(( $(cat "$COUNT" 2>/dev/null || echo 0) + 1 ))
              echo "$n" > "$COUNT"
              echo "heard=$FEEDBACK/$ITERATION" >> "$WARDRIK_OUTPUT"
              """,
              "env" => %{
                "FEEDBACK" => "${{ sent_back.feedback }}",
                "ITERATION" => "${{ sent_back.iteration }}"
              }
            }
          ]
        },
        "security" => %{
          "needs" => "code",
          "runs-on" => "box",
          "steps" => [%{"run" => "sleep 0.3; cat \"$COUNT\""}]
        },
        "review" => %{
          "needs" => "code",
          "runs-on" => "box",
          "steps" => [
            %{
              "id" => "check",
              "run" => """
              n=$(cat "$COUNT")
              if [ "$n" -lt 3 ]; then echo "again=true"; else echo "again=false"; fi >> "$WARDRIK_OUTPUT"
              echo "n=$n" >> "$WARDRIK_OUTPUT"
              """
            }
          ],
          "send-back" => %{
            "to" => "code",
            "if" => "steps.check.outputs.again == 'true'",
            "feedback" => "Try again after ${{ steps.check.outputs.n }}.",
            "max-iterations" => most
          }
        }
      }
    }
  end

  test "sends work back until the job that sends it is done, with feedback", context do
    run = start(context, loop(context, 3))

    assert %Run{status: :success} = run
    assert %JobRun{attempt: 3, outputs: %{"heard" => "Try again after 2./3"}} = run.jobs["code"]
    assert %JobRun{attempt: 3, status: :success} = run.jobs["review"]

    assert %JobRun{attempt: 3, status: :success, steps: [%StepRun{log: "3\n"}]} =
             run.jobs["security"]

    assert %{"code" => %{"from" => "review", "iteration" => 3}} = run.sent_back
  end

  test "fails the job that sends work back once max-iterations is spent", context do
    run = start(context, loop(context, 2))

    assert %Run{status: :failure} = run
    assert %JobRun{attempt: 2} = run.jobs["code"]

    assert %JobRun{
             status: :failure,
             error: "code ran 2 times, the most max-iterations allows" <> _rest
           } =
             run.jobs["review"]

    {:ok, %Run{status: :running}} = Engine.rerun(context.wardrik, run.id)
    again = wait(run.id)

    assert %Run{status: :success} = again
    assert %JobRun{attempt: 3} = again.jobs["code"]
  end

  test "runs a job once for each combination of its matrix, each on its own machine", context do
    fields = %{
      "name" => "matrix",
      "jobs" => %{
        "plan" => %{
          "runs-on" => "box",
          "outputs" => %{"tasks" => "${{ steps.list.outputs.tasks }}"},
          "steps" => [
            %{
              "id" => "list",
              "run" => ~s(echo 'tasks={"task": ["a", "b", "c"]}' >> "$WARDRIK_OUTPUT")
            }
          ]
        },
        "work" => %{
          "needs" => "plan",
          "runs-on" => "box",
          "strategy" => %{
            "matrix" => "${{ fromJSON(needs.plan.outputs.tasks) }}",
            "max-parallel" => 2
          },
          "steps" => [
            %{
              "id" => "do",
              "run" => """
              test ! -f mine || exit 1
              echo "$TASK" > mine
              echo "$TASK"
              """,
              "env" => %{"TASK" => "${{ matrix.task }}"}
            }
          ]
        },
        "after" => %{
          "needs" => "work",
          "runs-on" => "box",
          "steps" => [
            %{"run" => "echo \"$RESULT\"", "env" => %{"RESULT" => "${{ needs.work.result }}"}}
          ]
        }
      }
    }

    run = start(context, fields)

    assert %Run{status: :success} = run
    assert %JobRun{status: :success, instances: instances} = run.jobs["work"]

    assert [
             %JobRun{matrix: %{"task" => "a"}, status: :success, steps: [%StepRun{log: "a\n"}]},
             %JobRun{matrix: %{"task" => "b"}, status: :success},
             %JobRun{matrix: %{"task" => "c"}, status: :success}
           ] = instances

    assert %JobRun{steps: [%StepRun{log: "success\n"}]} = run.jobs["after"]
  end

  test "cancels a matrix's other combinations when one fails, unless fail-fast is false",
       context do
    matrix = fn fail_fast ->
      %{
        "name" => "fail-fast",
        "jobs" => %{
          "work" => %{
            "runs-on" => "box",
            "strategy" => %{"matrix" => %{"n" => [1, 2]}, "fail-fast" => fail_fast},
            "steps" => [
              %{
                "run" => "if [ \"$N\" = 1 ]; then exit 1; fi; sleep 0.5; echo slow",
                "env" => %{"N" => "${{ matrix.n }}"}
              }
            ]
          }
        }
      }
    end

    fast = start(context, matrix.(true))
    assert %Run{status: :failure} = fast

    assert %JobRun{
             status: :failure,
             instances: [%JobRun{status: :failure}, %JobRun{status: :cancelled}]
           } =
             fast.jobs["work"]

    slow = start(context, matrix.(false))

    assert %JobRun{
             status: :failure,
             instances: [
               %JobRun{status: :failure},
               %JobRun{status: :success, steps: [%StepRun{log: "slow\n"}]}
             ]
           } = slow.jobs["work"]
  end

  test "gives each combination's agent step its own typed outputs", context do
    definition = %{"agent" => "acme/reviewer", "model" => "anthropic:claude-haiku-4-5"}
    run!(context.scope, "agent.define", definition)

    Wardrik.Testing.Model.answer(context.fake, fn request ->
      [%{role: :system}, %{content: content} | _rest] = Wardrik.Testing.Model.messages(request)
      prompt = Enum.map_join(content, & &1.text)
      [area] = Regex.run(~r/Review (\w+)/, prompt, capture: :all_but_first)

      case Wardrik.Testing.Model.messages(request) do
        [_system, _asked] ->
          calling([call("c-#{area}", "workflow_result", %{"score" => String.length(area)})])

        _called ->
          answer("Done.")
      end
    end)

    fields = %{
      "name" => "fan-out",
      "jobs" => %{
        "review" => %{
          "strategy" => %{"matrix" => %{"area" => ["security", "style"]}},
          "steps" => [
            %{
              "id" => "ask",
              "agent" => "acme/reviewer",
              "prompt" => "Review ${{ matrix.area }}.",
              "outputs" => %{"score" => %{"type" => "integer"}}
            }
          ]
        }
      }
    }

    run = start(context, fields)

    assert %Run{status: :success} = run

    assert %JobRun{
             instances: [
               %JobRun{steps: [%StepRun{outputs: %{"score" => 8}}]},
               %JobRun{steps: [%StepRun{outputs: %{"score" => 5}}]}
             ]
           } = run.jobs["review"]
  end

  test "carries on a matrix after a restart, starting the combinations still waiting", context do
    count = Path.join(context.root, "count")
    go = Path.join(context.root, "go")

    fields = %{
      "name" => "durable-matrix",
      "env" => %{"COUNT" => count, "GO" => go},
      "jobs" => %{
        "work" => %{
          "runs-on" => "box",
          "strategy" => %{"matrix" => %{"n" => [1, 2, 3]}, "max-parallel" => 1},
          "steps" => [
            %{"run" => "echo \"$N\" >> \"$COUNT\"", "env" => %{"N" => "${{ matrix.n }}"}},
            %{"run" => "while [ ! -f \"$GO\" ]; do sleep 0.05; done"}
          ]
        }
      }
    }

    {:ok, %Run{id: id}} = Engine.start(context.scope, fields)
    :ok = Engine.subscribe(context.wardrik, id)

    receive do
      {Engine,
       %Run{id: ^id, jobs: %{"work" => %JobRun{instances: [%JobRun{steps: [_echo]} | _rest]}}}} ->
        :ok
    after
      5_000 -> flunk("the first combination didn't start")
    end

    stop_supervised!(Wardrik)
    start_supervised!({Wardrik, context.wardrik})
    :ok = Engine.subscribe(context.wardrik, id)
    File.touch!(go)

    assert %Run{status: :success, jobs: %{"work" => %JobRun{instances: instances}}} = wait(id)
    assert Enum.all?(instances, &(&1.status == :success))
    assert File.read!(count) == "1\n2\n3\n"
  end
end
