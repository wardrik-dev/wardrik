defmodule Wardrik.Triggers.ConditionsTest do
  use ExUnit.Case, async: true

  alias Wardrik.Expression
  alias Wardrik.Triggers.Conditions

  defp rewrite(old) do
    {:ok, text} = Conditions.rewrite(old)
    text
  end

  defp holds?(old, event) do
    {:ok, expression} =
      old
      |> rewrite()
      |> Expression.parse(["event"])

    Expression.true?(expression, %{"event" => event})
  end

  test "rewrites conditions as a policy writes them into an expression on event" do
    assert rewrite("action = opened") == "event.action == 'opened'"
    assert rewrite("action != opened") == "event.action != 'opened'"
    assert rewrite("size > 5, size <= 10") == "event.size > 5 && event.size <= 10"
    assert rewrite("level = 3") == "event.level == 3"
    assert rewrite(~s(title = "it's")) == "event.title == 'it''s'"
    assert rewrite("data.issue.id = *") == "event.data.issue.id != null"
    assert rewrite("ref = refs/heads/*") == "startsWith(event.ref, 'refs/heads/')"
    assert rewrite("name = *-bot") == "endsWith(event.name, '-bot')"
    assert rewrite("name != *fix*") == "!(contains(event.name, 'fix'))"

    assert rewrite(["action = a, x = 1", "action = b"]) ==
             "(event.action == 'a' && event.x == 1) || event.action == 'b'"

    assert Conditions.rewrite("opened") == :error
  end

  test "matches the same requests as the conditions did" do
    assert holds?("action = completed, run.conclusion = failure", %{
             "action" => "completed",
             "run" => %{"conclusion" => "FAILURE"}
           })

    refute holds?("action = completed", %{"action" => "requested"})
    assert holds?("data.issue.id = *", %{"data" => %{"issue" => %{"id" => "42"}}})
    refute holds?("data.issue.id = *", %{"data" => %{}})
    assert holds?("count > 4", %{"count" => "5"})
  end

  test "rewrites a stored trigger's when, and leaves other triggers alone" do
    old = %{"name" => "ci", "webhook" => %{"secret" => "${S}", "when" => ["action = a"]}}

    assert %{"webhook" => %{"secret" => "${S}", "when" => "event.action == 'a'"}} =
             Conditions.rewrite_trigger(old)

    daily = %{"name" => "daily", "every" => "1d"}
    assert Conditions.rewrite_trigger(daily) == daily
  end
end
