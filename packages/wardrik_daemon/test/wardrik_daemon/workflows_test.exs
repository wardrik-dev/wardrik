defmodule WardrikDaemon.WorkflowsTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Workflows

  @moduletag :tmp_dir

  @steps "jobs:\n  read:\n    steps:\n      - agent: triage\n        prompt: Read it.\n"

  test "reads each file as the workflow its name names", %{tmp_dir: dir} do
    dir
    |> Path.join("triage.yaml")
    |> File.write!(@steps)

    dir
    |> Path.join("named.yml")
    |> File.write!("name: named\n" <> @steps)

    assert {:ok, %{"triage" => triage, "named" => %{"name" => "named"}}} = Workflows.read(dir)
    assert %{"name" => "triage", "jobs" => %{"read" => _job}} = triage
    none = Path.join(dir, "none")
    assert Workflows.read(none) == {:ok, %{}}
  end

  test "says which file doesn't read, and why", %{tmp_dir: dir} do
    path = Path.join(dir, "other.yaml")

    for {text, why} <- [
          {"name: else\n" <> @steps, "the workflow's name is else, but the file's name is other"},
          {"jobs: [\n", "isn't YAML"},
          {"- a\n", "is a map with jobs"},
          {"jobs: {read: {steps: []}}\n", "read"}
        ] do
      File.write!(path, text)
      assert {:error, message} = Workflows.read(dir)
      assert message =~ path <> ": "
      assert message =~ why
    end
  end
end
