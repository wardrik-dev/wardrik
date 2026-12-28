defmodule WardrikWeb.WorkflowYamlTest do
  use ExUnit.Case, async: true

  alias WardrikWeb.WorkflowYaml

  @file_text """
  description: Fixes each new issue.
  on:
    webhook:
      header: X-Signature
      when: event.action == 'created'
    workflow_dispatch:
      inputs:
        issue:
          description: The issue to fix.
          type: string
          required: true
  jobs:
    triage:
      outputs:
        fixable: ${{ steps.read.outputs.fixable }}
      steps:
        - id: read
          agent: fixer
          prompt: |
            Read the issue.

            1. Find its cause.
          outputs:
            fixable:
              type: boolean
        - run: mix test
    fix:
      needs: triage
      if: needs.triage.outputs.fixable == 'true'
      strategy:
        matrix:
          area:
            - web
            - core
      steps:
        - uses: tool/github/create_issue
          agent: fixer
          with: {}
      send-back:
        to: triage
        if: failure()
        max-iterations: 3
  """

  test "writes a definition in the order that workflow files use" do
    fields = YamlElixir.read_from_string!(@file_text)
    written = WorkflowYaml.write(fields)

    assert YamlElixir.read_from_string!(written) == fields
    assert list_lines(written) == list_lines(@file_text)
    assert written =~ "prompt: |\n"
  end

  test "lists each job after the jobs that it needs, and jobs that need each other last" do
    jobs = %{
      "a" => %{"needs" => ["b", "c"]},
      "b" => %{"needs" => "c"},
      "c" => %{},
      "x" => %{"needs" => "y"},
      "y" => %{"needs" => "x"}
    }

    assert WorkflowYaml.list_jobs(%{"jobs" => jobs}) == ["c", "b", "a", "x", "y"]
    assert WorkflowYaml.list_jobs(%{"jobs" => "none"}) == []
  end

  defp list_lines(text) do
    for line <- String.split(text, "\n"),
        [name | _rest] = String.split(line, ":"),
        do: name
  end
end
