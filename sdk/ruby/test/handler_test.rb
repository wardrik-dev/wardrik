# frozen_string_literal: true

require "test_helper"
require "stringio"

class HandlerTest < Minitest::Test
  SECRET = "whsec_#{Base64.strict_encode64(Random.bytes(24))}"
  OLD = "whsec_#{Base64.strict_encode64(Random.bytes(24))}"
  OTHER = "whsec_#{Base64.strict_encode64(Random.bytes(24))}"

  class RefundOrder < Wardrik::Tool
    description "Refund part of an order."
    idempotent

    def self.tool_name = "refund_order"
    before_execute :check_amount

    def execute(order_id:, amount:)
      {order_id:, amount:, key: context.idempotency_key, agent: context.agent, user: context.user, metadata: context.metadata}
    end

    private

    def check_amount
      deny "Refunds over $5,000 aren't allowed." if arguments[:amount] > 5_000
      confirm "Refund $#{arguments[:amount]}?" if arguments[:amount] > 500
    end
  end

  def setup
    @client = Wardrik::Client.new(url: "http://127.0.0.1:1", token: "wdk_secret", name: "shop")
    @client.with_tools([RefundOrder])
  end

  def sign(body, secret, at: Time.now.to_i)
    key = Base64.strict_decode64(secret.delete_prefix("whsec_"))
    signature = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, "msg_1.#{at}.#{body}"))
    {"HTTP_WEBHOOK_ID" => "msg_1", "HTTP_WEBHOOK_TIMESTAMP" => at.to_s, "HTTP_WEBHOOK_SIGNATURE" => "v1,#{signature}"}
  end

  def request(handler, body, headers, method: "POST")
    handler.call({"REQUEST_METHOD" => method, "rack.input" => StringIO.new(body)}.merge(headers))
  end

  def post(message, handler: @client.handler(secret: SECRET), secret: SECRET, at: Time.now.to_i)
    body = JSON.generate(message)
    status, headers, chunks = request(handler, body, sign(body, secret, at: at))
    [status, headers, chunks.join.empty? ? nil : JSON.parse(chunks.join)]
  rescue JSON::ParserError
    [status, headers, chunks.join]
  end

  def call(arguments, **meta)
    {"jsonrpc" => "2.0", "id" => 7, "method" => "tools/call",
     "params" => {"name" => "refund_order", "arguments" => arguments, "_meta" => {"idempotencyKey" => "call_1"}.merge(meta.transform_keys(&:to_s))}}
  end

  def test_lists_its_tools_for_a_signed_request
    status, headers, answer = post({"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})

    assert_equal 200, status
    assert_equal "application/json", headers["content-type"]
    assert_equal 1, answer["id"]
    assert_equal ["refund_order"], answer["result"]["tools"].map { |tool| tool["name"] }
  end

  def test_runs_a_call_with_what_meta_says
    _, _, answer = post(call({"order_id" => "A1", "amount" => 20}, agent: "agt_1", principal: "cust_42", metadata: {"plan" => "pro"}))

    assert_equal({"order_id" => "A1", "amount" => 20, "key" => "call_1", "agent" => "agt_1", "user" => "cust_42", "metadata" => {"plan" => "pro"}},
      answer["result"]["structuredContent"])
  end

  def test_confirms_denies_and_runs_a_confirmed_call_again
    _, _, confirm = post(call({"order_id" => "A1", "amount" => 600}))
    assert_equal({"confirmation" => "Refund $600?"}, confirm["result"]["_meta"])

    _, _, confirmed = post(call({"order_id" => "A1", "amount" => 600}, confirmed: true))
    assert_equal 600, confirmed["result"]["structuredContent"]["amount"]

    _, _, denied = post(call({"order_id" => "A1", "amount" => 9_000}))
    assert_equal "Refunds over $5,000 aren't allowed.", denied["result"]["content"][0]["text"]
  end

  def test_answers_unknown_tools_and_methods_with_json_rpc_errors
    assert_equal(-32_602, post({"jsonrpc" => "2.0", "id" => 2, "method" => "tools/call", "params" => {"name" => "nope"}})[2]["error"]["code"])
    assert_equal(-32_601, post({"jsonrpc" => "2.0", "id" => 3, "method" => "resources/list"})[2]["error"]["code"])
  end

  def test_refuses_a_body_that_is_not_one_json_rpc_message
    status, _, chunks = request(@client.handler(secret: SECRET), "{", sign("{", SECRET))
    assert_equal [400, -32_700], [status, JSON.parse(chunks.join)["error"]["code"]]

    status, _, batch = post([{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}])
    assert_equal [400, -32_600], [status, batch["error"]["code"]]
  end

  def test_accepts_a_notification_with_no_answer
    assert_equal [202, {}, nil], post({"jsonrpc" => "2.0", "method" => "notifications/initialized"})
  end

  def test_refuses_a_wrong_missing_old_or_tampered_signature
    listing = {"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}
    handler = @client.handler(secret: SECRET)
    body = JSON.generate(listing)

    assert_equal 401, post(listing, secret: OTHER).first
    assert_equal 401, post(listing, at: Time.now.to_i - 6 * 60).first
    assert_equal 401, request(handler, body, {}).first
    assert_equal 401, request(handler, body, sign("#{body} ", SECRET)).first
  end

  def test_accepts_any_of_its_secrets_and_any_of_the_signatures
    listing = {"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}
    assert_equal 200, post(listing, handler: @client.handler(secret: [SECRET, OLD]), secret: OLD).first

    body = JSON.generate(listing)
    headers = sign(body, SECRET)
    headers["HTTP_WEBHOOK_SIGNATURE"] = "#{sign(body, OTHER)["HTTP_WEBHOOK_SIGNATURE"]} #{headers["HTTP_WEBHOOK_SIGNATURE"]}"
    assert_equal 200, request(@client.handler(secret: SECRET), body, headers).first
  end

  def test_reads_a_body_that_middleware_already_read
    body = JSON.generate({"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
    input = StringIO.new(body)
    input.read

    status, = @client.handler(secret: SECRET).call({"REQUEST_METHOD" => "POST", "rack.input" => input}.merge(sign(body, SECRET)))
    assert_equal 200, status
  end

  def test_refuses_any_method_but_post
    assert_equal [405, {"allow" => "POST"}, []], request(@client.handler(secret: SECRET), "", {}, method: "GET")
  end

  def test_reads_its_secret_from_the_environment_and_needs_one
    ENV["WARDRIK_WORKER_SECRET"] = SECRET
    assert_equal 200, post({"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}, handler: @client.handler).first

    ENV.delete("WARDRIK_WORKER_SECRET")
    assert_raises(ArgumentError) { @client.handler }
  ensure
    ENV.delete("WARDRIK_WORKER_SECRET")
  end

  def test_offers_the_default_tools_read_again_for_each_request
    tools = []
    client = Wardrik::Client.new(url: "http://127.0.0.1:1", token: "wdk_secret", default_tools: -> { tools })
    handler = client.handler(secret: SECRET)
    listing = {"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}

    assert_equal [], post(listing, handler: handler)[2]["result"]["tools"]
    tools << RefundOrder
    assert_equal ["refund_order"], post(listing, handler: handler)[2]["result"]["tools"].map { |tool| tool["name"] }
  end

  def test_the_rails_handler_makes_the_clients_handler_on_its_first_request
    handler = Wardrik.handler
    Wardrik.configure do |config|
      config.url = "http://127.0.0.1:1"
      config.token = "wdk_secret"
      config.tools = [RefundOrder]
    end
    ENV["WARDRIK_WORKER_SECRET"] = SECRET

    assert_equal ["refund_order"], post({"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}, handler: handler)[2]["result"]["tools"].map { |tool| tool["name"] }
  ensure
    ENV.delete("WARDRIK_WORKER_SECRET")
    Wardrik.configure do |config|
      config.url = config.token = config.tools = nil
    end
  end
end
