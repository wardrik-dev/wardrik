# frozen_string_literal: true

require "test_helper"

class WorkerTest < Minitest::Test
  class FakeSocket
    attr_reader :sent

    def initialize
      @sent = Queue.new
    end

    def send_text(text)
      @sent << JSON.parse(text)
    end
  end

  def setup
    @socket = FakeSocket.new
    tool = Wardrik::BlockTool.new("find_order", description: "Find an order.", input: {number: {type: "string"}}, title: nil,
      read_only: true, idempotent: false, timeout: nil, max_result_bytes: nil,
      block: proc { |number:, context:| "#{number} for #{context.agent}" })
    @session = Wardrik::Worker::Session.new(@socket, "shop", -> { {"find_order" => tool} })
  end

  def answer
    Timeout.timeout(2) { @socket.sent.pop }
  end

  def test_introduces_itself_and_lists_its_tools
    @session.receive({"id" => 1, "method" => "initialize", "params" => {}})
    assert_equal({"name" => "shop", "version" => Wardrik::VERSION}, answer["result"]["serverInfo"])

    @session.receive({"id" => 2, "method" => "tools/list"})
    assert_equal ["find_order"], answer["result"]["tools"].map { |tool| tool["name"] }
  end

  def test_answers_a_call_with_its_context
    @session.receive({"id" => 3, "method" => "tools/call", "params" => {"name" => "find_order", "arguments" => {"number" => "1042"}, "_meta" => {"agent" => "agt_1"}}})

    assert_equal({"jsonrpc" => "2.0", "id" => 3, "result" => {"content" => [{"type" => "text", "text" => "1042 for agt_1"}]}}, answer)
  end

  class RefundTool < Wardrik::Tool
    description "Refunds an order"
    before_execute { confirm "Refund #{arguments[:order_id]}?" }

    def execute(order_id:) = {order_id:, account: context.metadata[:account], user: context.user, conversation: context.conversation}
  end

  def test_asks_to_confirm_and_runs_once_the_call_comes_back_confirmed
    session = Wardrik::Worker::Session.new(@socket, "shop", -> { {"refund" => Wardrik::ToolOffer.new(RefundTool)} })
    meta = {"idempotencyKey" => "call_1", "principal" => "ana", "conversation" => "cnv_1", "metadata" => {"account" => "acct_7"}}

    session.receive({"id" => 6, "method" => "tools/call", "params" => {"name" => "refund", "arguments" => {"order_id" => "A1"}, "_meta" => meta}})
    assert_equal({"isError" => true, "content" => [{"type" => "text", "text" => "Refund A1?"}], "_meta" => {"confirmation" => "Refund A1?"}}, answer["result"])

    session.receive({"id" => 7, "method" => "tools/call", "params" => {"name" => "refund", "arguments" => {"order_id" => "A1"}, "_meta" => meta.merge("confirmed" => true)}})
    assert_equal({"order_id" => "A1", "account" => "acct_7", "user" => "ana", "conversation" => "cnv_1"}, answer["result"]["structuredContent"])
  end

  def test_refuses_an_unknown_tool_and_method
    @session.receive({"id" => 4, "method" => "tools/call", "params" => {"name" => "nope"}})
    assert_equal(-32_602, answer["error"]["code"])

    @session.receive({"id" => 5, "method" => "resources/list"})
    assert_equal(-32_601, answer["error"]["code"])
  end

  def test_announces_new_tools
    @session.announce

    assert_equal "notifications/tools/list_changed", answer["method"]
  end

  def test_stops_by_listing_no_tools_and_waits_until_the_server_sends_no_more_calls
    draining = Thread.new { @session.drain(5) }
    assert_equal "notifications/tools/list_changed", answer["method"]

    @session.receive({"id" => 8, "method" => "tools/list"})
    assert_equal({"tools" => []}, answer["result"])
    assert_equal({"jsonrpc" => "2.0", "id" => "drained", "method" => "ping"}, answer)

    @session.receive({"id" => 9, "method" => "tools/call", "params" => {"name" => "find_order", "arguments" => {"number" => "1042"}}})
    assert_equal(-32_602, answer["error"]["code"])
    assert draining.alive?

    @session.receive({"jsonrpc" => "2.0", "id" => "drained", "result" => {}})
    assert draining.join(2)
  end

  def test_waits_a_random_time_up_to_the_delay_before_it_connects_again
    waits = 100.times.map { Wardrik::Worker.jitter(4.0) }

    assert(waits.all? { |wait| wait >= 0 && wait < 4.0 })
    assert_operator waits.uniq.size, :>, 90
  end
end
