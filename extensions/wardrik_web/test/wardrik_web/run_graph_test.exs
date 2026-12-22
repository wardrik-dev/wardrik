defmodule WardrikWeb.RunGraphTest do
  use ExUnit.Case, async: true

  alias WardrikWeb.RunGraph

  defp job(id, needs, status \\ "success"),
    do: %{"id" => id, "needs" => needs, "status" => status, "steps" => []}

  test "puts each job one column after the last job that it needs" do
    jobs = [job("a", []), job("b", []), job("c", ["a"]), job("d", ["b", "c"])]

    assert %{nodes: nodes, edges: edges} = RunGraph.lay_out(jobs)

    assert Map.new(nodes, &{&1.job["id"], {&1.x, &1.y}}) == %{
             "a" => {0, 0},
             "b" => {0, 100},
             "c" => {236, 0},
             "d" => {472, 0}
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
end
