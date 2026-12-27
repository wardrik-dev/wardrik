# frozen_string_literal: true

require "test_helper"

class StreamTest < Minitest::Test
  include Helpers

  def test_parses_server_sent_events_across_chunks
    parser = Wardrik::SSE.new
    messages = []

    ["id: 1\ndata: {\"a\"", ":1}\n\n: comment\r\ndata: x\r\ndata: y\r\n\r\n"].each do |chunk|
      parser.feed(chunk) { |message| messages << message }
    end

    assert_equal [Wardrik::SSE::Message.new(id: "1", data: "{\"a\":1}"), Wardrik::SSE::Message.new(id: nil, data: "x\ny")], messages
  end

  def test_resumes_after_the_cursor_when_the_server_fails
    stub_request(:get, "#{URL}/v1/agents/support/events")
      .with(headers: {"last-event-id" => "c1"}).to_return(sse([event("wardrik.run.started"), "c2"]))
    stub_request(:get, "#{URL}/v1/agents/support/events")
      .with(headers: {"last-event-id" => "c2"})
      .to_return({status: 503, body: ""}, sse([event("wardrik.run.completed"), "c3"]))
    events = client.agent("support").stream_events(after: "c1")

    events.stub(:sleep, nil) do
      assert_equal %w[wardrik.run.started wardrik.run.completed], events.first(2).map(&:type)
    end
    assert_equal "c3", events.cursor
  end

  def test_raises_a_client_error
    stub_request(:get, "#{URL}/v1/events?agents=a").to_return(json({"error" => {"type" => "forbidden", "message" => "No."}}, status: 403))

    assert_raises(Wardrik::PermissionDeniedError) { client.events.stream_list(agents: ["a"], after: "c1").first }
  end

  def test_starts_at_the_head_when_given_no_cursor
    stub_request(:get, "#{URL}/v1/agents/support").to_return(json({"cursor" => "head"}))
    stub_request(:get, "#{URL}/v1/agents/support/events")
      .with(headers: {"last-event-id" => "head", "accept" => "text/event-stream"}).to_return(sse([event("wardrik.run.started"), "c2"]))

    assert_equal "wardrik.run.started", client.agent("support").stream_events.first.type
  end

  def test_listen_returns_an_enumerator_without_a_block
    stub_request(:get, "#{URL}/v1/events?agents=a&types=wardrik.run.started").with(headers: {"last-event-id" => "c1"})
      .to_return(sse([event("wardrik.run.started"), "c2"], [event("wardrik.run.started", run: "run2"), "c3"]))

    listened = client.listen(agents: ["a"], types: ["wardrik.run.started"], after: "c1").first(2)

    assert_equal %w[c2 c3], listened.map(&:last)
  end
end
