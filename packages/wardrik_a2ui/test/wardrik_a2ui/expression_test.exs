defmodule WardrikA2UI.ExpressionTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Expression
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Surface

  doctest WardrikA2UI.Conversion
  doctest WardrikA2UI.Pointer
  doctest WardrikA2UI.Template

  setup do
    data = %{
      "company" => "Acme",
      "agreed" => true,
      "at" => "2026-01-16T14:30:00Z",
      "employees" => [%{"name" => "Ana"}, %{"name" => "Bo", "tags" => ["a", "b"]}]
    }

    {:ok, surface} =
      Surface.create(%{"surfaceId" => "card", "dataModel" => data}, [Catalog.basic()])

    %{scope: Scope.root(surface)}
  end

  test "resolves absolute paths at the root, and relative ones in a template item", %{
    scope: scope
  } do
    item = Scope.enter(scope, "/employees/1")

    assert {:ok, "Acme"} = Expression.evaluate(scope, %{"@path" => "/company"})
    assert {:ok, "Bo"} = Expression.evaluate(item, %{"@path" => "name"})
    assert {:ok, "Acme"} = Expression.evaluate(item, %{"@path" => "/company"})
    assert {:ok, nil} = Expression.evaluate(scope, %{"@path" => "/missing"})
    assert {:ok, "plain"} = Expression.evaluate(scope, "plain")
  end

  test "formats strings with bindings and nested calls", %{scope: scope} do
    item = Scope.enter(scope, "/employees/0")

    call =
      format(
        "${name} of ${/company}, #${@index(offset: 1)} at ${formatDate(value:${/at}, format:'h:mm a')}"
      )

    assert {:ok, "Ana of Acme, #1 at 2:30 PM"} = Expression.evaluate(item, call)
  end

  test "reads every kind of literal and escape in a template", %{scope: scope} do
    template =
      ~S|\${kept} ${formatNumber(value: 2.5, decimals: 1, grouping: false)} | <>
        ~S|${formatCurrency(value: ${/missing}, currency: "EUR")} ${not(value: true)}|

    assert {:error, _not_a_number} = Expression.evaluate(scope, format(template))

    assert {:ok, "${kept} 2.5 false"} =
             Expression.evaluate(
               scope,
               format(
                 ~S|\${kept} ${formatNumber(value: 2.5, decimals: 1, grouping: false)} ${not(value: true)}|
               )
             )

    assert {:error,
            %Error{surface_id: "card", message: "There is no function formatNumber" <> _rest}} =
             Expression.evaluate(scope, format("${formatNumber()}"))
  end

  test "refuses templates it can't read", %{scope: scope} do
    for template <- [
          "${/company",
          "${formatNumber(value: 1",
          "${formatNumber(value: 'open)}",
          "${formatNumber(value 1)}",
          "${formatNumber(value: /company"
        ] do
      assert {:error, %Error{code: "EXPRESSION_ERROR"}} =
               Expression.evaluate(scope, format(template))
    end
  end

  test "refuses a function from a catalog the surface doesn't have", %{scope: scope} do
    call = %{
      "@call" => "required",
      "catalogId" => "https://example.com/other.json",
      "args" => %{}
    }

    assert {:error,
            %Error{message: "The catalog https://example.com/other.json isn't available."}} =
             Expression.evaluate(scope, call)

    failing = %{"@call" => "formatNumber", "args" => %{"value" => [%{"@call" => "now"}]}}
    assert {:error, %Error{}} = Expression.evaluate(scope, failing)

    assert [%{"valid" => false}] =
             Expression.check(scope, [%{"condition" => %{"@call" => "now"}}])
  end

  test "refuses @index outside a template", %{scope: scope} do
    assert {:error,
            %Error{
              code: "EXPRESSION_ERROR",
              message: "@index is only available inside a template."
            }} =
             Expression.evaluate(scope, %{"@call" => "@index"})
  end

  test "refuses functions its catalog lacks, and openUrl outside a click", %{scope: scope} do
    assert {:error, %Error{code: "EXPRESSION_ERROR"}} =
             Expression.evaluate(scope, %{"@call" => "now", "args" => %{}})

    assert {:error, %Error{message: "openUrl runs only when a person clicks."}} =
             Expression.evaluate(scope, %{
               "@call" => "openUrl",
               "args" => %{"url" => "https://a.test"}
             })

    assert nil == Expression.read(scope, %{"@call" => "now"})
  end

  test "refuses an expression nested more than 100 deep", %{scope: scope} do
    deep =
      Enum.reduce(1..101, true, fn _level, inner ->
        %{"@call" => "not", "args" => %{"value" => inner}}
      end)

    assert {:error, %Error{message: "The expression nests more than 100 deep."}} =
             Expression.evaluate(scope, deep)
  end

  test "reports the checks that fail, with the message the spec chooses", %{scope: scope} do
    required = %{"@call" => "required", "args" => %{"value" => %{"@path" => "/missing"}}}

    assert [] = Expression.check(scope, [%{"condition" => %{"@path" => "/agreed"}}])

    assert [%{"message" => "Agree first."}] =
             Expression.check(scope, [
               %{"condition" => %{"@path" => "/company"}, "message" => "Agree first."}
             ])

    assert [%{"valid" => false, "message" => "This field is required.", "severity" => "error"}] =
             Expression.check(scope, [%{"condition" => required}])

    assert [%{"message" => "Fill it in."}] =
             Expression.check(scope, [%{"condition" => required, "message" => "Fill it in."}])

    both = %{"@call" => "and", "args" => %{"values" => [required, true]}}

    assert [%{"message" => "Both, please."}] =
             Expression.check(scope, [%{"condition" => both, "message" => "Both, please."}])
  end

  defp format(template), do: %{"@call" => "formatString", "args" => %{"value" => template}}
end
