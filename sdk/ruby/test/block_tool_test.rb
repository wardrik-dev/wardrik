# frozen_string_literal: true

require "test_helper"

class BlockToolTest < Minitest::Test
  def build(name = "find_order", **options, &block)
    defaults = {description: "Find an order.", input: {number: {type: "string"}, note: {type: "string"}}, title: nil,
                read_only: true, idempotent: false, timeout: nil, max_result_bytes: nil}
    Wardrik::BlockTool.new(name, **defaults, **options, block: block)
  end

  def context
    Wardrik::ToolCall.new(id: "key1", name: "find_order", agent: "agt_1", run: "run1")
  end

  def test_describes_the_tool_from_its_block
    tool = build(timeout: 5) { |number:, context:, note: nil| number }

    assert_equal(
      {
        "name" => "find_order",
        "description" => "Find an order.",
        "inputSchema" => {"type" => "object", "properties" => {"number" => {type: "string"}, "note" => {type: "string"}},
                          "required" => ["number"], "additionalProperties" => false},
        "annotations" => {"readOnlyHint" => true, "idempotentHint" => false, "openWorldHint" => false},
        "_meta" => {"timeoutMs" => 5000}
      },
      tool.describe
    )
  end

  def test_answers_a_hash_as_text_and_structured_content
    result = build { |number:| {number: number, status: "shipped"} }.call({"number" => "1042"}, context)

    assert_equal({"number" => "1042", "status" => "shipped"}, result["structuredContent"])
    assert_equal [{"type" => "text", "text" => %({"number":"1042","status":"shipped"})}], result["content"]
  end

  def test_answers_a_string_and_nil
    assert_equal [{"type" => "text", "text" => "shipped"}], build { |number:| "shipped" }.call({"number" => "1"}, context)["content"]
    assert_equal({"content" => []}, build { |number:| nil }.call({"number" => "1"}, context))
  end

  def test_passes_the_context_and_reports_the_cost
    seen = nil
    tool = build do |number:, context:|
      seen = [context.agent, context.run, context.idempotency_key]
      context.cost(0.25)
      context.cost(0.5)
      "ok"
    end

    result = tool.call({"number" => "1"}, context)

    assert_equal %w[agt_1 run1 key1], seen
    assert_equal({"costUsd" => 0.75}, result["_meta"])
  end

  def test_offers_an_open_world_tool_and_answers_with_the_labels_a_call_gave
    tool = build(open_world: true) do |number:, context:|
      context.label("outside")
      context.cost(0.5)
      "A customer's note."
    end

    assert tool.describe["annotations"]["openWorldHint"]
    assert_equal({"costUsd" => 0.5, "labels" => ["outside"]}, tool.call({"number" => "1"}, context)["_meta"])
  end

  def test_fails_the_call_with_the_message_of_an_exception
    result = build { |number:| raise ArgumentError, "No order #{number}." }.call({"number" => "9"}, context)

    assert_equal({"isError" => true, "content" => [{"type" => "text", "text" => "No order 9."}]}, result)
  end

  def test_says_which_arguments_are_wrong
    result = build { |number:| number }.call({"extra" => 1}, context)

    assert result["isError"]
    assert_equal "number: Field required\nextra: Extra inputs are not permitted", result["content"].first["text"]
  end

  def test_refuses_a_bad_name_and_a_negative_cost
    assert_raises(ArgumentError) { build("find order") { |number:| number } }
    assert_raises(ArgumentError) { context.cost(-1) }
    assert_raises(ArgumentError) { context.cost(Float::NAN) }
  end
end
