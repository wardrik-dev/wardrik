defmodule Wardrik.ExpressionTest do
  use ExUnit.Case, async: true

  alias Wardrik.Expression
  alias Wardrik.Expression.Template

  @event %{
    "action" => "Created",
    "count" => "5",
    "zero" => 0,
    "labels" => [%{"name" => "bug"}, %{"name" => "ui"}],
    "issue" => %{"id" => 42, "Title" => "Crash on save"}
  }

  defp evaluate(text) do
    {:ok, expression} = Expression.parse(text, ["event"])
    Expression.evaluate(expression, %{"event" => @event})
  end

  defp value(text) do
    {:ok, value} = evaluate(text)
    value
  end

  test "compares text without case, and other types as numbers" do
    assert value("event.action == 'created'")
    assert value("event.action != 'opened'")
    assert value("event.count == 5")
    assert value("'1' == 1")
    assert value("null == 0")
    assert value("true == 1")
    refute value("'abc' == 0")
    refute value("event.labels == event.labels")
    assert value("event.count > 4 && event.count <= 5")
    assert value("'b' > 'A'")
    refute value("'abc' < 1")
  end

  test "reads properties, indexes and filters, and a missing property is null" do
    assert value("event.issue.id") == 42
    assert value("event['issue']['id']") == 42
    assert value("event.labels[1].name") == "ui"
    assert value("event.labels.*.name") == ["bug", "ui"]
    assert value("event.issue.title") == "Crash on save"
    assert value("event.missing.deeper") == nil
    assert value("event.labels[5]") == nil
  end

  test "returns an operand from && and ||" do
    assert value("event.missing || 'none'") == "none"
    assert value("event.zero && 'never'") == 0
    assert value("event.action && event.issue.id") == 42
    assert value("!event.missing")
    refute value("!event.labels")
  end

  test "reads literals" do
    assert value("-1.5e1") == -15.0
    assert value("0x10") == 16
    assert value("'it''s'") == "it's"
    assert value("null") == nil
  end

  test "calls functions, named without case" do
    assert value("contains(event.labels.*.name, 'BUG')")
    assert value("contains(event.issue.title, 'crash')")
    assert value("startsWith(event.action, 'cr')")
    assert value("ENDSWITH(event.action, 'TED')")
    assert value("format('{0} {{{1}}}', event.action, event.issue.id)") == "Created {42}"
    assert value("join(event.labels.*.name)") == "bug,ui"
    assert value("join(event.labels.*.name, ' & ')") == "bug & ui"
    assert value("toJSON(event.labels[0])") == ~s({"name":"bug"})
    assert value("fromJSON('{\"a\": [1, 2]}').a[1]") == 2
  end

  test "returns an error when a function can't run" do
    assert {:error, "fromJSON was given text that isn't JSON"} = evaluate("fromJSON('{')")
    assert {:error, "format has {2}, but was given 1 values"} = evaluate("format('{2}', 1)")
  end

  test "takes an expression in ${{ }}" do
    assert {:ok, expression} = Expression.parse("${{ event.action == 'created' }}", ["event"])
    assert expression.text == "event.action == 'created'"
    assert Expression.true?(expression, %{"event" => @event})
  end

  test "refuses a context it isn't given, and says what doesn't read" do
    assert {:error, "evnt isn't a context. The contexts here are event"} =
             Expression.parse("evnt.action", ["event"])

    assert {:error, "= isn't part of an expression"} =
             Expression.parse("event.action = 'x'", ["event"])

    assert {:error, "the expression ends too soon"} = Expression.parse("event.a ==", ["event"])
    assert {:error, "a ) is missing"} = Expression.parse("(event.a", ["event"])
    assert {:error, "a string has no closing '"} = Expression.parse("'open", ["event"])

    assert {:error, "contains takes 2 arguments, not 1"} =
             Expression.parse("contains(event.a)", ["event"])

    assert {:error, "nope isn't a function. " <> _list} = Expression.parse("nope()", ["event"])
  end

  test "puts each expression's value in a template's text" do
    {:ok, template} =
      Template.parse("Fix ${{ event.issue.id }} (${{ event.labels.*.name }})", ["event"])

    assert {:ok, ~s(Fix 42 \(["bug","ui"]\))} = Template.render(template, %{"event" => @event})
    assert {:ok, plain} = Template.parse("no expressions", ["event"])
    assert {:ok, "no expressions"} = Template.render(plain, %{})
    assert {:error, "a ${{ has no }} after it"} = Template.parse("Fix ${{ event.a", ["event"])
  end

  test "reads status functions where the context job is given" do
    contexts = %{"job" => %{"status" => "failure"}}
    {:ok, failed} = Expression.parse("failure() && job.status != 'cancelled'", ["job"])
    {:ok, plain} = Expression.parse("job.status == 'success'", ["job"])

    assert {:ok, true} = Expression.evaluate(failed, contexts)
    assert Expression.checks_status?(failed)
    refute Expression.checks_status?(plain)

    {:ok, upper} = Expression.parse("SUCCESS()", ["job"])
    assert {:ok, false} = Expression.evaluate(upper, contexts)

    assert Expression.parse("always()", ["event"]) ==
             {:error, "always() can be used only in a workflow"}
  end
end
