require "test_helper"

class ChatTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    post session_path, params: { name: "Ana" }
  end

  test "sends a message and queues its reply" do
    assert_enqueued_with(job: ReplyJob) do
      post messages_path, params: { content: "Hi" }, as: :turbo_stream
    end

    assert_response :success
    assert_equal %w[user assistant], users(:ana).messages.ordered.last(2).map(&:role)
  end

  test "approves a call and follows the run" do
    approve = stub_request(:post, "#{WardrikStubs::URL}/v1/agents/agt_1/interrupts/call_1/approve").to_return(status: 200, body: "{}")

    assert_enqueued_with(job: FollowJob) do
      post approve_message_interrupt_path(messages(:waiting), "call_1")
    end

    assert_requested approve
    assert messages(:waiting).reload.streaming?
  end

  test "denies a call" do
    deny = stub_request(:post, "#{WardrikStubs::URL}/v1/agents/agt_1/interrupts/call_1/deny").to_return(status: 200, body: "{}")

    post deny_message_interrupt_path(messages(:waiting), "call_1")

    assert_requested deny
  end

  test "streams a live reply as server-sent events" do
    stub_ask
    stub_events("c1", started, delta("Hel"), delta("lo"), event("wardrik.run.completed"))

    get live_reply_path, params: { content: "Hi" }

    assert_equal "text/event-stream", response.media_type
    assert_includes response.body, %(event: delta\nid: run1:c11\ndata: {"delta":"Hel"})
    assert_includes response.body, %(event: reply\ndata: {"status":"completed")
  end
end
