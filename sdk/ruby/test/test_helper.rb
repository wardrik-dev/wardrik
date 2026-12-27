# frozen_string_literal: true

require "minitest/autorun"
require "webmock/minitest"
require "wardrik"

module Helpers
  URL = "http://wardrik.test"

  def client(**options)
    Wardrik::Client.new(url: URL, token: "wdk_test", **options)
  end

  def json(body, status: 200, headers: {})
    {status: status, body: JSON.generate(body), headers: {"content-type" => "application/json"}.merge(headers)}
  end

  def sse(*events)
    body = events.map { |event, id| "#{"id: #{id}\n" if id}data: #{JSON.generate(event)}\n\n" }.join
    {status: 200, body: body, headers: {"content-type" => "text/event-stream"}}
  end

  def event(type, data = {}, run: "run1")
    {"type" => type, "data" => data, "traceparent" => "00-#{run}-span-01"}
  end
end
