require "test_helper"

class ConversationTest < ActiveSupport::TestCase
  include Turbo::Broadcastable::TestHelper

  test "streams a reply into the page, then refreshes the page from the deployment" do
    stub_ask
    stub_events("c1", started, delta("Hello, "), delta("Ana."), event("wardrik.run.completed"))

    streams = capture_turbo_stream_broadcasts(conversations(:notes)) { conversations(:notes).reply("Hi") }

    assert_equal "refresh", streams.last["action"]
  end

  test "follows the run after a person answers, until it ends" do
    stub_events("c5", delta(" Deleted."), event("wardrik.run.completed"), delta(" Not this run."))

    streams = capture_turbo_stream_broadcasts(conversations(:notes)) { conversations(:notes).follow("c5") }

    assert_equal "refresh", streams.last["action"]
    refute streams.any? { |stream| stream.text.include?("Not this run") }
  end
end
