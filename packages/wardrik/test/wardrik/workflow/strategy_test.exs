defmodule Wardrik.Workflow.StrategyTest do
  use ExUnit.Case, async: true

  alias Wardrik.Workflow.Strategy

  @at [contexts: ["inputs", "needs"], at: "jobs.test.strategy"]

  defp combine(fields, contexts \\ %{}) do
    with {:ok, strategy} <- Strategy.decode(fields, @at),
         do: Strategy.combine(strategy, contexts)
  end

  test "combines every value of each list, less what exclude names" do
    fields = %{
      "matrix" => %{
        "os" => ["linux", "mac"],
        "db" => ["pg", "lite"],
        "exclude" => [%{"os" => "mac", "db" => "lite"}]
      }
    }

    assert {:ok, combinations} = combine(fields)

    assert Enum.sort_by(combinations, &{&1["os"], &1["db"]}) == [
             %{"os" => "linux", "db" => "lite"},
             %{"os" => "linux", "db" => "pg"},
             %{"os" => "mac", "db" => "pg"}
           ]
  end

  test "adds an include entry's values to the combinations it matches, or adds it" do
    fields = %{
      "matrix" => %{
        "os" => ["linux", "mac"],
        "include" => [
          %{"os" => "mac", "arch" => "arm"},
          %{"os" => "windows"},
          %{"color" => "green"}
        ]
      }
    }

    assert {:ok,
            [
              %{"os" => "linux", "color" => "green"},
              %{"os" => "mac", "arch" => "arm", "color" => "green"},
              %{"os" => "windows", "color" => "green"}
            ]} = combine(fields)
  end

  test "reads a matrix written as an expression when the job starts" do
    fields = %{"matrix" => "${{ fromJSON(needs.plan.outputs.tasks) }}", "max-parallel" => 2}
    tasks = ~s({"task": ["a", "b"]})
    contexts = %{"needs" => %{"plan" => %{"outputs" => %{"tasks" => tasks}}}}

    assert {:ok, [%{"task" => "a"}, %{"task" => "b"}]} = combine(fields, contexts)

    bad = %{"needs" => %{"plan" => %{"outputs" => %{"tasks" => ~s(["a"])}}}}
    assert {:error, "The matrix is a map of names to lists" <> _rest} = combine(fields, bad)
  end

  test "refuses a matrix that reads badly" do
    assert {:error, "jobs.test.strategy.matrix.os is a list with at least one value"} =
             combine(%{"matrix" => %{"os" => []}})

    many = %{"a" => Enum.to_list(1..30), "b" => Enum.to_list(1..10)}

    assert {:error, "jobs.test.strategy.matrix has 300 combinations, more than 256"} =
             combine(%{"matrix" => many})

    assert {:error, "jobs.test.strategy needs a matrix"} = combine(%{"fail-fast" => false})

    assert {:error, "jobs.test.strategy: max-parallel is a whole number above 0"} =
             combine(%{"matrix" => %{"a" => [1]}, "max-parallel" => 0})

    assert {:error, "jobs.test.strategy.matrix doesn't read" <> _rest} =
             combine(%{"matrix" => "${{ secrets.X }}"})
  end
end
