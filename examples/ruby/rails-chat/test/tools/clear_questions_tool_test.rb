require "test_helper"
require "wardrik/minitest"

class ClearQuestionsToolTest < ActiveSupport::TestCase
  setup do
    conversations(:notes).messages.create!([ { role: "user", content: "Where is my order?" }, { role: "user", content: "Can I return it?" } ])
    conversations(:bos).messages.create!(role: "user", content: "Bo's question")
  end

  test "asks the person to confirm, then deletes only their questions" do
    assert_confirms ClearQuestionsTool, "Delete your 2 past questions?", context: { agent: "agt_2" }
    assert_equal 2, users(:ana).messages.where(role: "user").count

    outcome = call_tool(ClearQuestionsTool, confirmed: true, context: { agent: "agt_2" })

    assert_equal "Deleted 2 questions.", outcome.value
    assert_empty users(:ana).messages.where(role: "user")
    assert_equal [ "Bo's question" ], users(:bo).messages.pluck(:content)
  end
end
