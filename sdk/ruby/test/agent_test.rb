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

  def test_sends_metadata_for_the_apps_own_tools
    stub_events(started, event("wardrik.run.completed"))

    client.agent("support").reply("Refund order A1.", id: "m1", metadata: {account: "acct_7"})

    assert_requested :post, "#{URL}/v1/agents/support/messages", body: {content: "Refund order A1.", id: "m1", metadata: {account: "acct_7"}}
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

  def test_streams_only_the_text_and_then_the_reply
    stub_events(started, event("wardrik.message.delta", {"delta" => "Hel"}), event("wardrik.message.delta", {"delta" => "lo"}),
      completed_message("Hello"), event("wardrik.run.completed"))

    stream = client.agent("support").stream("Hi", id: "m1")

    assert_equal %w[Hel lo], stream.text.to_a
    assert_equal ["completed", "Hello"], [stream.reply.status, stream.reply.text]
    assert_equal "c6", stream.cursor
  end

  def test_ends_the_stream_when_the_run_waits
    stub_events(started, event("wardrik.run.interrupted", {"interrupts" => [{"id" => "call_1"}]}), event("wardrik.run.completed"))

    stream = client.agent("support").stream("Refund it", id: "m1")

    assert_equal %w[wardrik.run.started wardrik.run.interrupted], stream.map(&:type)
    assert stream.reply.waiting?
    assert_equal ["run1", "c3"], [stream.run, stream.cursor]
  end

  def test_follows_a_run_after_a_cursor
    stub_request(:get, "#{URL}/v1/agents/support/events").with(headers: {"last-event-id" => "c3"})
      .to_return(sse([event("wardrik.message.delta", {"delta" => "x"}, run: "other"), "c4"],
        [event("wardrik.message.delta", {"delta" => "Done."}), nil], [event("wardrik.run.completed"), "c5"]))

    stream = client.agent("support").follow("run1", after: "c3")

    assert_equal ["Done."], stream.text.to_a
    assert stream.reply.completed?
  end

  def test_yields_events_to_a_block_and_returns_the_stream
    stub_events(started, event("wardrik.run.completed"))
    types = []

    stream = client.agent("support").stream("Hi", id: "m1") { |each| types << each.type }

    assert_equal %w[wardrik.run.started wardrik.run.completed], types
    assert stream.reply.completed?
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

  def page(numbers, more:)
    {"items" => numbers.map { |n| {"id" => "msg-m#{n}", "kind" => "user", "text" => "Message #{n}"} }, "cursor" => "c9", "more" => more}
  end

  def test_reads_the_newest_20_items_unless_limit_says
    stub_request(:get, "#{URL}/v1/agents/support/timeline").with(query: {limit: "20"}).to_return(json(page([2], more: true)))
    stub_request(:get, "#{URL}/v1/agents/support/timeline").with(query: {limit: "5", before: "msg-m9"}).to_return(json(page([1], more: false)))

    assert client.agent("support").timeline.more
    refute client.agent("support").timeline(limit: 5, before: "msg-m9").more
  end

  def test_reads_every_page_newest_first
    timeline = "#{URL}/v1/agents/support/timeline"
    stub_request(:get, timeline).with(query: {limit: "2"}).to_return(json(page([5, 6], more: true)))
    stub_request(:get, timeline).with(query: {limit: "2", before: "msg-m5"}).to_return(json(page([3, 4], more: true)))
    stub_request(:get, timeline).with(query: {limit: "2", before: "msg-m3"}).to_return(json(page([2], more: false)))

    pages = client.agent("support").each_timeline_page(limit: 2).to_a

    assert_equal [%w[msg-m5 msg-m6], %w[msg-m3 msg-m4], %w[msg-m2]], pages.map { |each| each.items.map(&:id) }
  end

  def test_reads_no_page_after_the_loop_stops
    stub_request(:get, "#{URL}/v1/agents/support/timeline").with(query: {limit: "20"}).to_return(json(page([5], more: true)))

    first = client.agent("support").each_timeline_page.first

    assert_equal ["msg-m5"], first.items.map(&:id)
    assert_requested :get, "#{URL}/v1/agents/support/timeline", query: hash_including({}), times: 1
  end
end
