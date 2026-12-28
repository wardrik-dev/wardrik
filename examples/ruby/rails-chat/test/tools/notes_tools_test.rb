require "test_helper"
require "wardrik/minitest"

class NotesToolsTest < ActiveSupport::TestCase
  test "saves a note for the person who owns the calling agent" do
    assert call_tool(SaveNoteTool, context: { agent: "agt_2" }, body: "Pay rent").ok?

    assert_equal "Pay rent", users(:ana).notes.last.body
  end

  test "lists only the owner's notes, newest first" do
    outcome = call_tool(ListNotesTool, context: { agent: "agt_2" }, limit: 5)

    assert_equal [ "Call the bank", "Buy milk" ], outcome.value
  end

  test "asks the person to confirm, then deletes only their notes" do
    assert_confirms DeleteNotesTool, "Delete your 2 notes?", phrase: "DELETE", context: { agent: "agt_1" }
    assert_equal 2, users(:ana).notes.count

    outcome = call_tool(DeleteNotesTool, confirmed: true, context: { agent: "agt_1" })

    assert_equal "Deleted 2 notes.", outcome.value
    assert_empty users(:ana).notes
    assert_equal [ "Bo's note" ], users(:bo).notes.pluck(:body)
  end

  test "offers list_notes as a read-only tool with an optional limit" do
    tool = ListNotesTool.new

    assert_equal "list_notes", tool.name
    assert tool.read_only?
    assert_empty tool.parameters_schema["required"]
  end
end
