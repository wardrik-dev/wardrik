defmodule WardrikDiscord.TextTest do
  use ExUnit.Case, async: true

  alias WardrikDiscord.Text

  doctest Text

  test "escapes Markdown" do
    assert Text.escape("*a_b* [x](y) `c`") == "\\*a\\_b\\* \\[x\\]\\(y\\) \\`c\\`"
  end

  test "keeps a short text whole" do
    assert Text.split("hello") == ["hello"]
  end

  test "splits a long text at a line break, then at a space, past half the limit" do
    assert Text.split("aaaa bbbb\ncc dd", 12) == ["aaaa bbbb", "cc dd"]
    assert Text.split("aaaa bbbb cccc", 12) == ["aaaa bbbb", "cccc"]
    assert Text.split("abcdefghijklmn", 6) == ["abcdef", "ghijkl", "mn"]
  end

  test "counts graphemes, not bytes" do
    text = String.duplicate("é", 3_000)
    parts = Text.split(text)
    assert Enum.map(parts, &String.length/1) == [2_000, 1_000]
    assert Enum.join(parts) == text
  end

  test "clips with an ellipsis" do
    assert Text.clip("abcdef", 4) == "abc…"
    assert Text.clip("abc", 4) == "abc"
  end
end
