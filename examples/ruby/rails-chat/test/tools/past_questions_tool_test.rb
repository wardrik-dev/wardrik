require "test_helper"

class PastQuestionsToolTest < ActiveSupport::TestCase
  setup do
    users(:ana).messages.create!([ { role: "user", content: "Where is my order?" }, { role: "user", content: "Can I return it?" } ])
  end

  test "lists the person's questions, newest first" do
    questions = PastQuestionsTool.new.call(tool_call: Wardrik::ToolCall.new(agent: "agt_1"), limit: 2)

    assert_equal [ "Can I return it?", "Where is my order?" ], questions
  end

  test "is offered as a read-only tool with an optional limit" do
    tool = PastQuestionsTool.new

    assert_equal "past_questions", tool.name
    assert tool.read_only?
    assert_equal({ "type" => "integer", "description" => "How many questions to list, 10 by default" }, tool.parameters_schema["properties"]["limit"])
    assert_empty tool.parameters_schema["required"]
  end
end
