defmodule Wardrik.Runner.ScriptTest do
  use ExUnit.Case, async: true

  alias Wardrik.Runner.Script
  alias Wardrik.Runner.Step

  @moduletag :tmp_dir

  defp run_script(step, %{tmp_dir: tmp_dir}) do
    directory = Path.join(tmp_dir, "steps")
    script = Script.build(step, directory)
    {text, status} = System.cmd("sh", ["-c", script], cd: tmp_dir, stderr_to_stdout: true)
    outputs = read_outputs(directory)
    summary = File.read!(directory <> "/summary")
    {status, text, outputs, summary}
  end

  defp read_outputs(directory) do
    directory
    |> Path.join("output")
    |> File.read!()
    |> Script.read_outputs()
  end

  test "runs the step's script, which writes outputs and a summary", context do
    step = %Step{
      key: "run-1/test/1",
      machine: "run-1",
      timeout: 5_000,
      script: """
      echo "it's here"
      echo "verdict=pass" >> "$WARDRIK_OUTPUT"
      printf 'notes<<END\\nline one\\nline two\\nEND\\n' >> "$WARDRIK_OUTPUT"
      echo "## Passed" >> "$WARDRIK_SUMMARY"
      """
    }

    assert {0, "it's here\n", outputs, "## Passed\n"} = run_script(step, context)
    assert outputs == %{"verdict" => "pass", "notes" => "line one\nline two"}
  end

  test "stops at the first command that fails, and starts in the step's directory", context do
    File.mkdir_p!(context.tmp_dir <> "/app")

    step = %Step{
      key: "k",
      machine: "m",
      timeout: 5_000,
      directory: "app",
      script: "basename \"$PWD\"\nfalse\necho never"
    }

    assert {1, "app\n", %{}, ""} = run_script(step, context)
  end

  test "reads name=value lines and blocks, and skips other lines" do
    assert Script.read_outputs("a=1\nnot an output\nb=x=y\nc<<EOF\n\nEOF\na=2") ==
             %{"a" => "2", "b" => "x=y", "c" => ""}
  end
end
