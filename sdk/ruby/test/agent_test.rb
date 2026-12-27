# frozen_string_literal: true

require "test_helper"

class AgentTest < Minitest::Test
  include Helpers

  def setup
    stub_request(:post, "#{URL}/v1/agents/support/messages").to_return(json({"message" => {"id" => "m1", "cursor" => "c1"}}, status: 202))
  end

  def stub_events(*events)
    stub_request(:get, "#{URL}/v1/agents/support/events").with(headers: {"last-event-id" => "c1"})
      .to_return(sse(*events.each_with_index.map { |each, index| [each, "c#{index + 2}"] }))
  end

  def started = event("wardrik.run.started", {"run" => {"id" => "run1", "message_ids" => ["m1"]}})

  def completed_message(text) = event("wardrik.message.completed", {"message" => {"parts" => [{"type" => "text", "content" => text}]}})

  def test_replies_with_the_text_of_the_run
    stub_events(event("wardrik.run.started", {}, run: "other"), started, completed_message("Nothing."), event("wardrik.run.completed"))

    reply = client.agent("support").reply("What's on fire?", id: "m1")

    assert reply.completed?
    assert_equal ["Nothing.", "run1", "m1"], [reply.text, reply.run, reply.message]
    assert_requested :post, "#{URL}/v1/agents/support/messages", body: {content: "What's on fire?", id: "m1"}
  end

  def test_replies_waiting_with_the_interrupts
    stub_events(started, event("wardrik.run.interrupted", {"interrupts" => [{"id" => "call_1"}]}))

    reply = client.agent("support").reply("Refund order 42", id: "m1")

    assert reply.waiting?
    assert_equal ["call_1"], reply.interrupts.map(&:id)
  end

  def test_streams_only_the_run_that_answers_the_message
    stub_events(event("wardrik.message.delta", {"delta" => "x"}, run: "other"), started,
      event("wardrik.message.delta", {"delta" => "Hi"}), event("wardrik.run.completed"))

    types = client.agent("support").stream("Hello", id: "m1").map(&:type)

    assert_equal %w[wardrik.run.started wardrik.message.delta wardrik.run.completed], types
  end

  def test_approves_and_denies_an_interrupt
    approve = stub_request(:post, "#{URL}/v1/agents/support/interrupts/call_1/approve").to_return(json({}))
    deny = stub_request(:post, "#{URL}/v1/agents/support/interrupts/call_2/deny").with(body: {reason: "Not now."}).to_return(json({}))
    agent = client.agent("support")

    agent.approve("call_1")
    agent.deny("call_2", reason: "Not now.")

    assert_requested approve
    assert_requested deny
  end
end
