require "test_helper"

class ChatTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    post session_path, params: { name: "Ana" }
  end

  test "lists the person's agents and their conversations" do
    get agents_path

    assert_select "h2", text: "Notes"
    assert_select "h2", text: "Research"
    assert_select "h2", text: "Bo's agent", count: 0
  end

  test "creates an agent in the deployment" do
    created = stub_request(:post, "#{WardrikStubs::URL}/v1/owners/me/agents")
      .with { |request| JSON.parse(request.body)["display_name"] == "Support" }
      .to_return(status: 201, body: { id: "agt_9" }.to_json, headers: { "content-type" => "application/json" })

    post agents_path, params: { name: "Support" }

    assert_requested created
    assert_equal "agt_9", users(:ana).agents.find_by!(name: "Support").wardrik_id
  end

  test "saves no agent and shows the error when the deployment refuses" do
    stub_request(:post, "#{WardrikStubs::URL}/v1/owners/me/agents")
      .to_return(status: 500, body: { error: { message: "The deployment is down." } }.to_json, headers: { "content-type" => "application/json" })

    assert_no_difference -> { Agent.count } do
      post agents_path, params: { name: "Support" }
    end
    follow_redirect!

    assert_select "p.alert", /couldn't create the agent/
  end

  test "starts a conversation with one of the person's agents, and never another person's" do
    assert_difference -> { agents(:research).conversations.count } do
      post agent_conversations_path(agents(:research))
    end
    assert_redirected_to agents(:research).conversations.last

    post agent_conversations_path(agents(:bos))
    assert_response :not_found
  end

  test "sends a message and queues its reply" do
    assert_enqueued_with(job: ReplyJob) do
      post conversation_messages_path(conversations(:notes)), params: { content: "Hi" }, as: :turbo_stream
    end

    assert_response :success
    assert_equal %w[user assistant], conversations(:notes).messages.ordered.last(2).map(&:role)
  end

  test "approves a call through the conversation's agent and follows the run" do
    approve = stub_request(:post, "#{WardrikStubs::CONVERSATION}/interrupts/call_1/approve").to_return(status: 200, body: "{}")

    assert_enqueued_with(job: FollowJob) do
      post approve_message_interrupt_path(messages(:waiting), "call_1")
    end

    assert_requested approve
    assert messages(:waiting).reload.streaming?
  end

  test "denies a call" do
    deny = stub_request(:post, "#{WardrikStubs::CONVERSATION}/interrupts/call_1/deny").to_return(status: 200, body: "{}")

    post deny_message_interrupt_path(messages(:waiting), "call_1")

    assert_requested deny
  end

  test "can't answer another person's call" do
    waiting = conversations(:bos).messages.create!(role: "assistant", status: "waiting", interrupts: [ { id: "call_2" } ])

    post approve_message_interrupt_path(waiting, "call_2")

    assert_response :not_found
  end

  test "streams a live reply as server-sent events" do
    stub_ask
    stub_events("c1", started, delta("Hel"), delta("lo"), event("wardrik.run.completed"))

    get conversation_live_reply_path(conversations(:notes)), params: { content: "Hi" }

    assert_equal "text/event-stream", response.media_type
    assert_includes response.body, %(event: delta\nid: run1:c11\ndata: {"delta":"Hel"})
    assert_includes response.body, %(event: reply\ndata: {"status":"completed")
  end
end
