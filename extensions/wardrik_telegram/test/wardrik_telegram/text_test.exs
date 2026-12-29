defmodule WardrikTelegram.TextTest do
  use ExUnit.Case, async: true

  alias WardrikTelegram.Text

  test "escapes HTML and Markdown" do
    assert Text.escape("a < b & c > d") == "a &lt; b &amp; c &gt; d"
    assert Text.escape_markdown("a_b *c*") == "a\\_b \\*c\\*"
  end

  test "clips with an ellipsis" do
    assert Text.clip("hello", 5) == "hello"
    assert Text.clip("hello!", 5) == "hell…"
  end

  test "splits at a line break, then at a space, past half the limit" do
    assert Text.split("short", 10) == ["short"]
    assert Text.split("aaaaaa\nbbbbbb", 10) == ["aaaaaa", "bbbbbb"]
    assert Text.split("aaaaaa bbbbbb", 10) == ["aaaaaa", "bbbbbb"]
    assert Text.split("aaaaaaaaaaaa", 10) == ["aaaaaaaaaa", "aa"]
  end

  test "keeps formatting, and turns images into links" do
    assert Text.keep_text("**a** <b>b</b> 1 < 2") == "**a** <b>b</b> 1 < 2"
    assert Text.keep_text("![x](https://e.co/a.png)") == "[x](https://e.co/a.png)"
    assert Text.keep_text("![x][1]\n\n[1]: https://e.co/a.png") =~ ~r/\A\[x\]\[1\]/
  end

  test "shows any other HTML as written" do
    assert Text.keep_text("<img src=x>") == "\\<img src=x>"
    assert Text.keep_text("<TG-button>go</TG-button>") == "\\<TG-button>go\\</TG-button>"
    assert Text.keep_text("<b><video src=x></b>") == "<b>\\<video src=x></b>"
    assert Text.keep_text("<!-- x -->") == "\\<!-- x -->"
  end

  test "leaves code alone, and isn't fooled by an escaped backtick" do
    assert Text.keep_text("`<img>`") == "`<img>`"
    assert Text.keep_text("```\n<img>\n```") == "```\n<img>\n```"
    assert Text.keep_text("\\`<img>\\`") == "\\`\\<img>\\`"
  end
end
