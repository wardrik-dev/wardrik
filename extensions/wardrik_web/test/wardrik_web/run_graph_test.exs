defmodule WardrikWeb.RunGraphTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias WardrikWeb.RunGraph

  defp job(id, needs, status \\ "success"),
    do: %{"id" => id, "needs" => needs, "status" => status, "steps" => []}

  test "puts each job one column after the last job that it needs" do
    jobs = [job("a", []), job("b", []), job("c", ["a"]), job("d", ["b", "c"])]

    assert %{nodes: nodes, edges: edges} = RunGraph.lay_out(jobs)

    assert Map.new(nodes, &{&1.job["id"], {&1.x, &1.y}}) == %{
             "a" => {0, 0},
             "b" => {0, 100},
             "c" => {268, 0},
             "d" => {536, 0}
           }

    assert [_one, _two, _three] = edges
  end

  test "shows first the job that failed, else the one that runs, else the last" do
    assert RunGraph.choose([job("a", []), job("b", [], "failure"), job("c", [], "running")]) ==
             "b"

    assert RunGraph.choose([job("a", []), job("c", [], "running")]) == "c"
    assert RunGraph.choose([job("a", []), job("c", [])]) == "c"
    assert RunGraph.choose([]) == nil
  end

  test "says how long a job ran, or has run so far" do
    now = ~U[2026-12-22 12:00:00Z]

    last = fn started, ended ->
      RunGraph.last(%{"started_at" => started, "finished_at" => ended}, now)
    end

    assert last.("2026-12-22T11:59:51Z", nil) == "9s"
    assert last.("2026-12-22T11:00:00Z", "2026-12-22T11:04:05Z") == "4m 05s"
    assert last.("2026-12-22T09:58:00Z", nil) == "2h 02m"
    assert last.(nil, nil) == ""
  end

  test "draws a workflow's jobs before any run, with each condition and send-back" do
    plan = fn id, needs, fields ->
      Map.merge(
        %{
          "id" => id,
          "name" => id,
          "needs" => needs,
          "if" => "success()",
          "send_back" => nil,
          "steps" => [%{"id" => "step-1", "name" => "step-1"}]
        },
        fields
      )
    end

    jobs = [
      plan.("triage", [], %{}),
      plan.("fix", ["triage"], %{"if" => "needs.triage.outputs.fixable == 'true'"}),
      plan.("review", ["fix"], %{"send_back" => %{"to" => "fix", "max_iterations" => 3}})
    ]

    html =
      (&RunGraph.plan/1)
      |> render_component(jobs: jobs)
      |> LazyHTML.from_fragment()

    assert html
           |> LazyHTML.query(".run-node.plan .name")
           |> Enum.map(&LazyHTML.text/1)
           |> Enum.map(&String.trim/1) == ["triage", "fix", "review"]

    assert html
           |> LazyHTML.query(".run-node.plan .usual")
           |> Enum.map(&LazyHTML.text/1)
           |> Enum.map(&String.trim/1) == ["", "if needs.triage.outputs.fixable == 'true'", ""]

    assert html
           |> LazyHTML.query(".send-back text")
           |> LazyHTML.text() == "sends back: fix runs up to 3 times"
  end
end
