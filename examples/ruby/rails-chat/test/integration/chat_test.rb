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

  test "starts an agent in the deployment" do
    created = stub_request(:post, "#{WardrikStubs::URL}/v1/owners/me/agents")
      .with { |request| JSON.parse(request.body)["display_name"] == "Support" }
      .to_return(status: 201, body: { id: "agt_9" }.to_json, headers: WardrikStubs::JSON_HEADERS)

    post agents_path, params: { name: "Support" }

    assert_requested created
    assert_equal "agt_9", users(:ana).agents.find_by!(name: "Support").wardrik_id
  end

  test "saves no agent and shows the error when the deployment refuses" do
    stub_request(:post, "#{WardrikStubs::URL}/v1/owners/me/agents")
      .to_return(status: 500, body: { error: { message: "The deployment is down." } }.to_json, headers: WardrikStubs::JSON_HEADERS)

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

  test "shows the conversation and its waiting calls from the deployment" do
    stub_conversation(
      items: [ { id: "msg-1", kind: "user", text: "Delete my notes" }, run_item("waiting", text: "I'll ask you first.", interrupts: [ interrupt ]) ],
      interrupts: [ interrupt ]
    )

    get conversation_path(conversations(:notes))

    assert_select ".message.user", text: "Delete my notes"
    assert_select ".message.assistant", text: /I'll ask you first/
    assert_select ".interrupt p", text: "Delete your 2 notes?"
    assert_select "form[action=?]", approve_conversation_interrupt_path(conversations(:notes), "call_1")
    assert_select "label", text: "Type DELETE to approve"
    assert_select "input[name=phrase][required]"
  end

  test "shows a call that someone approved elsewhere as answered on the next load" do
    stub_conversation(items: [ { id: "msg-1", kind: "user", text: "Delete my notes" }, run_item("completed", text: "Deleted 2 notes.") ])

    get conversation_path(conversations(:notes))

    assert_select ".message.assistant", text: /Deleted 2 notes/
    assert_select ".interrupt", count: 0
  end

  test "shows the newest messages, and a link to the older ones while older ones remain" do
    stub_conversation(items: [ { id: "msg-21", kind: "user", text: "Hi again" } ], more: true)

    get conversation_path(conversations(:notes))

    assert_select ".message.user", text: "Hi again"
    assert_select "turbo-frame#messages_before_msg-21 a[href=?]", conversation_messages_path(conversations(:notes), before: "msg-21")
  end

  test "shows no link to older messages when the newest page holds them all" do
    stub_conversation(items: [ { id: "msg-1", kind: "user", text: "Hi" } ])

    get conversation_path(conversations(:notes))

    assert_select "a.older", count: 0
  end

  test "shows the page before a message in place of its link" do
    older = stub_timeline(items: [ { id: "msg-1", kind: "user", text: "First" }, run_item("completed", text: "Hello.") ], before: "msg-21")

    get conversation_messages_path(conversations(:notes), before: "msg-21")

    assert_requested older
    assert_select "turbo-frame#messages_before_msg-21 .message.user", text: "First"
    assert_select "turbo-frame#messages_before_msg-21 .message.assistant", text: /Hello/
    assert_select "a.older", count: 0
  end

  test "can't read the messages of another person's conversation" do
    get conversation_messages_path(conversations(:bos), before: "msg-21")

    assert_response :not_found
  end

  test "sends a message and queues its reply" do
    assert_enqueued_with(job: ReplyJob, args: [ conversations(:notes), "Hi" ]) do
      post conversation_messages_path(conversations(:notes)), params: { content: "Hi" }, as: :turbo_stream
    end

    assert_response :success
  end

  test "approves the last waiting call through the conversation's agent and follows the run" do
    stub_request(:get, WardrikStubs::CONVERSATION)
      .to_return({ status: 200, body: { cursor: "c5", interrupts: [ interrupt ] }.to_json, headers: WardrikStubs::JSON_HEADERS },
        { status: 200, body: { cursor: "c6", interrupts: [] }.to_json, headers: WardrikStubs::JSON_HEADERS })
    approve = stub_request(:post, "#{WardrikStubs::CONVERSATION}/interrupts/call_1/approve").to_return(status: 200, body: "{}")

    assert_enqueued_with(job: FollowJob, args: [ conversations(:notes), "c5" ]) do
      post approve_conversation_interrupt_path(conversations(:notes), "call_1"), params: { phrase: "DELETE" }
    end

    assert_requested approve.with(body: { phrase: "DELETE" }.to_json)
  end

  test "says which phrase to type when the person types the wrong one" do
    stub_request(:get, WardrikStubs::CONVERSATION)
      .to_return(status: 200, body: { cursor: "c5", interrupts: [ interrupt ] }.to_json, headers: WardrikStubs::JSON_HEADERS)
    error = { error: { type: "invalid_request", message: "Type \"DELETE\" to approve this call." } }
    stub_request(:post, "#{WardrikStubs::CONVERSATION}/interrupts/call_1/approve")
      .to_return(status: 400, body: error.to_json, headers: WardrikStubs::JSON_HEADERS)

    post approve_conversation_interrupt_path(conversations(:notes), "call_1"), params: { phrase: "delete" }

    assert_response :unprocessable_entity
    assert_equal "Type \"DELETE\" to approve this call.", response.body
  end

  test "denies a call and waits for the run's other calls" do
    stub_request(:get, WardrikStubs::CONVERSATION)
      .to_return(status: 200, body: { cursor: "c5", interrupts: [ interrupt("call_2") ] }.to_json, headers: WardrikStubs::JSON_HEADERS)
    deny = stub_request(:post, "#{WardrikStubs::CONVERSATION}/interrupts/call_1/deny").to_return(status: 200, body: "{}")

    assert_no_enqueued_jobs(only: FollowJob) do
      post deny_conversation_interrupt_path(conversations(:notes), "call_1")
    end

    assert_requested deny
  end

  test "can't answer a call in another person's conversation" do
    post approve_conversation_interrupt_path(conversations(:bos), "call_2")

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
