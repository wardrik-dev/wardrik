ENV["RAILS_ENV"] ||= "test"
ENV["WARDRIK_URL"] = "http://wdk_tools@wardrik.test"
ENV["WARDRIK_APP_URL"] = "http://wdk_app@wardrik.test"
require_relative "../config/environment"
require "rails/test_help"
require "webmock/minitest"
require "turbo/broadcastable/test_helper"

module WardrikStubs
  URL = "http://wardrik.test"
  CONVERSATION = "#{URL}/v1/agents/agt_1/conversations/cnv_1"

  def stub_ask(cursor: "c1")
    stub_request(:post, "#{CONVERSATION}/messages")
      .to_return(status: 202, body: { message: { id: "m1", cursor: cursor } }.to_json, headers: { "content-type" => "application/json" })
  end

  def stub_events(after, *events)
    body = events.each_with_index.map { |event, index| "id: c#{index + 10}\ndata: #{event.to_json}\n\n" }.join
    stub_request(:get, "#{CONVERSATION}/events").with(headers: { "last-event-id" => after })
      .to_return(status: 200, body: body, headers: { "content-type" => "text/event-stream" })
  end

  def event(type, data = {})
    { type: type, data: data, traceparent: "00-run1-span-01" }
  end

  def started
    event("wardrik.run.started", run: { id: "run1", message_ids: [ "m1" ] })
  end

  def delta(text)
    event("wardrik.message.delta", delta: text)
  end
end

module ActiveSupport
  class TestCase
    fixtures :all
    include WardrikStubs
  end
end
