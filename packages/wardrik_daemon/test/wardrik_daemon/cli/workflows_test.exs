defmodule WardrikDaemon.CLI.WorkflowsTest do
  use WardrikDaemon.CLICase, async: true

  setup context do
    config = Path.join(context.env["WARDRIK_CONFIG_DIR"], "config.yaml")
    File.write!(config, "runners: {here: {local: true}}\n", [:append])

    write(context, "workflows/greet.yaml", """
    on:
      workflow_dispatch:
        inputs:
          who: {default: you}
    jobs:
      say:
        runs-on: here
        steps:
          - run: echo "Hello, $WHO!"
            env: {WHO: "${{ inputs.who }}"}
      shout:
        needs: say
        runs-on: here
        steps:
          - run: echo done
      fan:
        needs: say
        runs-on: here
        strategy:
          matrix: {part: [1, 2]}
        steps:
          - run: echo "part $PART"
            env: {PART: "${{ matrix.part }}"}
    """)

    write(context, "workflows/broken.yaml", """
    jobs:
      build:
        runs-on: here
        steps:
          - run: echo "compiler says no"; exit 1
    """)

    context
  end

  setup :start_daemon

  defp write_edit(context, name, text) do
    path = Path.join([context.root, "edits", name])

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(path, text)
    path
  end

  test "runs a workflow, watches it to the end, then lists, shows and counts its runs", context do
    assert {0, listed} = wardrik(context, ["workflow", "ls"])
    assert listed =~ ~r/^WORKFLOW\s+OWNER\s+FROM\s+LAST RUN$/m
    assert listed =~ ~r/^greet\s+deployment\s+config\s+—$/m

    argv = ["workflow", "run", "greet", "--input", "who=Ana", "--watch"]
    assert {0, watched} = wardrik(context, argv)
    assert watched =~ "● say started"
    assert watched =~ ~r/✔ say › step-1 success/
    assert watched =~ ~r/✔ shout success/
    assert watched =~ ~r/✔ fan \(part=1\) › step-1 success/
    assert watched =~ ~r/✔ fan \(part=2\) › step-1 success/
    assert [_whole, id] = Regex.run(~r/Run (wfr_\S+) success after/, watched)

    assert {0, listed} = wardrik(context, ["workflow", "ls"])
    assert listed =~ ~r/^greet\s+deployment\s+config\s+success, /m

    assert {0, runs} = wardrik(context, ["workflow", "runs", "greet"])
    assert runs =~ ~r/^RUN\s+STATUS\s+STARTED\s+TOOK\s+BY$/m
    assert runs =~ ~r/^#{id}\s+success\s+/m

    assert {0, viewed} = wardrik(context, ["workflow", "view", id])
    assert viewed =~ ~r/^#{id}\s+greet\s+success/m
    assert viewed =~ ~r/^  ✔ say/m
    assert viewed =~ ~r/^      ✔ step-1/m

    assert {0, json} = wardrik(context, ["workflow", "view", id, "--json"])
    assert %{"id" => ^id, "jobs" => [%{"id" => "say"} | _later]} = JSON.decode!(json)

    assert {0, stats} = wardrik(context, ["workflow", "stats", "greet"])
    assert stats =~ "The last 1 runs: 100% succeeded"
    assert stats =~ ~r/^JOB AND STEP\s+RUNS\s+SUCCEEDED/m
    assert stats =~ ~r/^say\s+1\s+100%/m
    assert stats =~ ~r/^  step-1\s+1\s+100%/m

    assert {0, started} = wardrik(context, ["workflow", "run", "greet"])
    assert started =~ ~r/^Started wfr_\S+\. Follow it with `wardrik workflow watch wfr_\S+`\.$/m
  end

  test "shows the log of a step that failed, and exits 1 until its rerun succeeds", context do
    assert {1, watched} = wardrik(context, ["workflow", "run", "broken", "--watch"])
    assert watched =~ "✖ build › step-1 failure"
    assert watched =~ "    compiler says no"
    assert [_whole, id] = Regex.run(~r/Run (wfr_\S+) failure after/, watched)

    assert {0, viewed} = wardrik(context, ["workflow", "view", id])
    assert viewed =~ ~r/^      ✖ step-1/m
    assert viewed =~ "compiler says no"

    assert {1, rerun} = wardrik(context, ["workflow", "rerun", id, "--watch"])
    assert rerun =~ ~r/build › step-1 failure/

    assert {0, cancelled} = wardrik(context, ["workflow", "cancel", id])
    assert cancelled == "#{id} is failure.\n"

    assert failing(context, ["workflow", "view", "wfr_none"]) =~ "no workflow run wfr_none"
  end

  test "checks, saves and removes an owner's workflows, and keeps workflows/ for its files",
       context do
    greet =
      write_edit(context, "greet.yaml", "jobs: {a: {runs-on: here, steps: [{run: echo}]}}\n")

    assert failing(context, ["workflow", "save", greet]) =~ "greet"

    hello =
      write_edit(context, "hello.yaml", "jobs: {a: {runs-on: here, steps: [{run: echo}]}}\n")

    assert {0, "hello can be saved.\n"} = wardrik(context, ["workflow", "check", hello])

    assert {0, saved} = wardrik(context, ["workflow", "save", hello, "--org", "acme"])
    assert saved == "Saved hello for acme. Start it with `wardrik workflow run hello`.\n"

    assert {0, listed} = wardrik(context, ["workflow", "ls", "--org", "acme"])
    assert listed =~ ~r/^hello\s+acme\s+runtime\s+—$/m

    broken =
      write_edit(
        context,
        "bad.yaml",
        "jobs: {a: {needs: nowhere, runs-on: here, steps: [{run: echo}]}}\n"
      )

    assert failing(context, ["workflow", "check", broken]) =~ "nowhere"

    list = write_edit(context, "list.yaml", "- a\n")
    assert failing(context, ["workflow", "check", list]) =~ "isn't a workflow"

    assert {0, "Removed hello.\n"} =
             wardrik(context, ["workflow", "rm", "hello", "--org", "acme"])
  end
end
