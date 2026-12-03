defmodule Wardrik.Tool.NameTest do
  use ExUnit.Case, async: true

  alias Wardrik.Tool.Name

  @long "billing__INVOICES_CREATE_INVOICE_LINE_ITEM_WITH_TAX_AND_DISCOUNT_DETAILS"

  test "keeps a name that follows the rules" do
    assert "linear__search_issues" = Name.for_model("linear__search_issues")
    assert "get-weather" = Name.for_model("get-weather")
  end

  test "shortens a long name the same way every time" do
    name = Name.for_model(@long)

    assert "billing__INVOICES_CREATE_INVOICE_LINE_ITEM_WITH_TAX_AND_3a18ccff" = name
    assert String.length(name) <= 64
    assert ReqLLM.Tool.valid_name?(name)
  end

  test "gives different results for names that differ only after 55 characters" do
    refute Name.for_model(@long <> "_A") == Name.for_model(@long <> "_B")
  end

  test "replaces characters a provider refuses" do
    assert "docs_search_a7e557a3" = Name.for_model("docs.search")

    for name <- ["1password__list", "a--b"] do
      for_model = Name.for_model(name)
      assert ReqLLM.Tool.valid_name?(for_model), for_model
    end
  end
end
