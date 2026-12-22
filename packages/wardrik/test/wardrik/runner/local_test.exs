defmodule Wardrik.Runner.LocalTest do
  use ExUnit.Case, async: true

  alias Wardrik.Runner.Local
  alias Wardrik.Runner.Result
  alias Wardrik.Runner.Step

  @moduletag :tmp_dir

  defp step(key, script, fields \\ []),
    do:
      struct!(Step, [key: key, machine: "run_1-fixer", script: script, timeout: 5_000] ++ fields)

  test "runs steps of one machine in one directory, with only PATH, HOME and their env", %{
    tmp_dir: root
  } do
    opts = [root: root]

    write =
      step("a", "echo kept > notes.txt\necho \"name=$NAME\" >> \"$WARDRIK_OUTPUT\"",
        env: %{"NAME" => "fix"}
      )

    read = step("b", "cat notes.txt\nenv | cut -d= -f1 | sort | tr '\\n' ' '")

    assert {:ok, %Result{status: 0, outputs: %{"name" => "fix"}}} = Local.run(write, opts)
    assert {:ok, %Result{status: 0, output: output}} = Local.run(read, opts)
    assert output =~ "kept\n"
    assert output =~ "HOME PATH"
    refute output =~ "WARDRIK_LOCAL"
  end

  test "returns the same result for a key that already ran", %{tmp_dir: root} do
    once = step("once", "date +%s%N")

    assert {:ok, %Result{output: first}} = Local.run(once, root: root)
    assert {:ok, %Result{output: ^first}} = Local.run(once, root: root)
  end

  test "keeps a failing step's status, and stops a step at its timeout", %{tmp_dir: root} do
    failing = step("fail", "exit 3")
    slow = step("slow", "sleep 5", timeout: 1_000)

    assert {:ok, %Result{status: 3}} = Local.run(failing, root: root)
    assert {:error, "The step was stopped at its timeout." <> _rest} = Local.run(slow, root: root)
  end

  test "deletes a machine's directory", %{tmp_dir: root} do
    machine = Path.join(root, "run_1-fixer")
    touch = step("a", "touch file")

    {:ok, _result} = Local.run(touch, root: root)
    assert File.exists?(machine <> "/file")

    assert :ok = Local.release("run_1-fixer", root: root)
    refute File.exists?(machine)
    assert :ok = Local.release("run_1-fixer", root: root)
  end
end
