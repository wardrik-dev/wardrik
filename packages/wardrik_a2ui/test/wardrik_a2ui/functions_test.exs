defmodule WardrikA2UI.FunctionsTest do
  use ExUnit.Case, async: true

  alias WardrikA2UI.Functions

  doctest WardrikA2UI.Functions

  test "formats numbers and amounts" do
    assert {:ok, "1,234,567"} = Functions.call("formatNumber", %{"value" => 1_234_567})

    assert {:ok, "1234.50"} =
             Functions.call("formatNumber", %{"value" => 1234.5, "grouping" => false})

    assert {:ok, "-1,000.0"} =
             Functions.call("formatNumber", %{"value" => -1000, "decimals" => 1})

    assert {:ok, "$1,234.50"} =
             Functions.call("formatCurrency", %{"value" => 1234.5, "currency" => "USD"})

    assert {:ok, "-¥500"} =
             Functions.call("formatCurrency", %{"value" => -500, "currency" => "JPY"})

    assert {:ok, "CHF 3.00"} =
             Functions.call("formatCurrency", %{"value" => 3, "currency" => "CHF"})

    assert {:error, _not_a_number} = Functions.call("formatNumber", %{"value" => "many"})
  end

  test "formats dates with the catalog's tokens" do
    at = "2026-01-16T14:30:05Z"

    assert {:ok, "Jan 16, 2026"} =
             Functions.call("formatDate", %{"value" => at, "format" => "MMM dd, yyyy"})

    assert {:ok, "14:30"} = Functions.call("formatDate", %{"value" => at, "format" => "HH:mm"})
    assert {:ok, "2:30 PM"} = Functions.call("formatDate", %{"value" => at, "format" => "h:mm a"})

    assert {:ok, "Friday, 16 January"} =
             Functions.call("formatDate", %{"value" => at, "format" => "EEEE, d MMMM"})

    assert {:ok, "26-01-16 at 00"} =
             Functions.call("formatDate", %{
               "value" => "2026-01-16",
               "format" => "yy-MM-dd 'at' HH"
             })

    assert {:ok, "1970"} = Functions.call("formatDate", %{"value" => 0, "format" => "yyyy"})

    assert {:error, _not_a_date} =
             Functions.call("formatDate", %{"value" => "soon", "format" => "yyyy"})
  end

  test "formats every date token, in the morning and at noon" do
    morning = "2026-03-02T09:05:07Z"

    assert {:ok, "3/2 Mon 9 09:05:07 AM"} =
             Functions.call("formatDate", %{"value" => morning, "format" => "M/d E H hh:mm:ss a"})

    assert {:ok, "12 PM"} =
             Functions.call("formatDate", %{"value" => "2026-03-02T12:00:00Z", "format" => "h a"})

    assert {:error, _no_format} = Functions.call("formatDate", %{"value" => morning})
    assert {:error, _not_a_date} = Functions.call("formatDate", %{"value" => [], "format" => "d"})
  end

  test "refuses arguments a function doesn't take" do
    assert {:error, "There is no function now with these arguments."} = Functions.call("now", %{})
    assert {:error, _no_currency} = Functions.call("formatCurrency", %{"value" => 1})
    assert {:ok, "1"} = Functions.call("formatNumber", %{"value" => 1.2, "decimals" => "many"})
  end

  test "pluralizes, preferring the exact categories given" do
    words = %{"one" => "1 item", "other" => "items"}

    assert {:ok, "1 item"} = Functions.call("pluralize", Map.put(words, "value", 1))
    assert {:ok, "a pair"} = Functions.call("pluralize", %{"value" => 2, "two" => "a pair"})
    assert {:ok, ""} = Functions.call("pluralize", %{"value" => 1})
    assert {:ok, "items"} = Functions.call("pluralize", Map.put(words, "value", 0))

    zero =
      words
      |> Map.put("value", 0)
      |> Map.put("zero", "none")

    assert {:ok, "none"} = Functions.call("pluralize", zero)
  end

  test "checks values" do
    assert {:ok, %{"valid" => true}} = Functions.call("email", %{"value" => "ana@acme.test"})
    assert {:ok, %{"valid" => false}} = Functions.call("email", %{"value" => "ana"})
    assert {:ok, %{"valid" => false}} = Functions.call("email", %{"value" => nil})
    assert {:ok, %{"valid" => false}} = Functions.call("length", %{"value" => nil, "min" => 1})

    assert {:ok, %{"valid" => false, "message" => "Enter at least 3 characters."}} =
             Functions.call("length", %{"value" => "ab", "min" => 3})

    assert {:ok, %{"valid" => true}} = Functions.call("length", %{"value" => [1, 2], "max" => 2})

    assert {:ok, %{"valid" => false, "message" => "Enter a number at most 10."}} =
             Functions.call("numeric", %{"value" => "12", "max" => 10})

    assert {:ok, %{"valid" => false, "message" => "Enter a number."}} =
             Functions.call("numeric", %{"value" => "x", "min" => 1})

    assert {:ok, false} = Functions.call("or", %{"values" => [false, %{"valid" => false}]})
    assert {:ok, true} = Functions.call("not", %{"value" => 0})
  end

  test "matches patterns of the A2UI dialect, and refuses the rest" do
    assert {:ok, %{"valid" => true}} =
             Functions.call("regex", %{"value" => "ab12", "pattern" => "^[a-z]+\\d+$"})

    assert {:ok, %{"valid" => false}} =
             Functions.call("regex", %{"value" => "AB", "pattern" => "^[a-z]+$"})

    for pattern <- [
          "(\\w)\\1",
          "(?<=a)b",
          "(?<name>a)",
          "\\p{L}",
          "(?i)a",
          String.duplicate("a", 257)
        ] do
      assert {:error, _refused} = Functions.call("regex", %{"value" => "a", "pattern" => pattern})
    end

    assert {:error, "The pattern can't be read."} =
             Functions.call("regex", %{"value" => "a", "pattern" => "(a"})

    assert {:ok, %{"valid" => false}} = Functions.call("regex", %{"value" => 1, "pattern" => "1"})

    long = String.duplicate("a", 4097)

    assert {:ok, %{"valid" => false}} =
             Functions.call("regex", %{"value" => long, "pattern" => "a"})
  end

  test "stops a pattern that backtracks too much" do
    value = String.duplicate("a", 30) <> "!"

    assert {:error, "The pattern takes too long to match."} =
             Functions.call("regex", %{"value" => value, "pattern" => "^(a+)+$"})
  end
end
