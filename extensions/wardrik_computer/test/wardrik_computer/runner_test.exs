defmodule WardrikComputer.RunnerTest do
  use ExUnit.Case, async: true

  alias Wardrik.Runner.Result
  alias Wardrik.Runner.Step
  alias WardrikComputer.Computer
  alias WardrikComputer.Template
  alias WardrikComputer.Test.Local

  @moduletag :tmp_dir

  setup %{tmp_dir: root} = context do
    name = Module.concat(__MODULE__, "T#{context.line}")
    directory = Path.join(root, "work")
    File.mkdir_p!(directory)

    start_supervised!(
      {WardrikComputer,
       name: name,
       adapter: {Local, root: root, test: self()},
       sweep: :infinity,
       templates: [app: [image: "node:24", directory: directory]]}
    )

    %{runner: {WardrikComputer.Runner, name: name, template: :app}, directory: directory}
  end

  defp step(key, script),
    do: %Step{key: key, machine: "run_1-ubuntu", script: script, timeout: 20_000}

  test "runs steps of one machine in one computer, and reads their outputs", context do
    write =
      step("run_1/build/1", "echo kept > notes.txt\necho 'verdict=pass' >> \"$WARDRIK_OUTPUT\"")

    read =
      step("run_1/check/1", "cat notes.txt\necho '## Checked' >> \"$WARDRIK_SUMMARY\"\nexit 2")

    assert {:ok, %Result{status: 0, outputs: %{"verdict" => "pass"}}} =
             Wardrik.Runner.run(context.runner, write)

    assert {:ok, %Result{status: 2, output: "kept\n", summary: "## Checked\n"}} =
             Wardrik.Runner.run(context.runner, read)
  end

  test "runs a key once", context do
    once = step("run_1/count/1", "echo ran >> log\nwc -l < log")

    assert {:ok, %Result{output: first}} = Wardrik.Runner.run(context.runner, once)
    assert {:ok, %Result{output: ^first}} = Wardrik.Runner.run(context.runner, once)
    assert String.trim(first) == "1"
  end

  test "deletes the machine's computer", context do
    template = Template.new!(:app, image: "node:24")
    %Computer{id: id} = Computer.for_machine("run_1-ubuntu", template)
    {:ok, _result} = Wardrik.Runner.run(context.runner, step("k", "true"))
    assert File.dir?("#{context.tmp_dir}/home/#{id}")

    assert :ok = Wardrik.Runner.release(context.runner, "run_1-ubuntu")
    assert_received {:deleted, ^id}
  end
end
