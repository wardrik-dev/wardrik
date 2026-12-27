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
end
