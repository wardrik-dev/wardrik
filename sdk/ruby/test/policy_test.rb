# frozen_string_literal: true

require "test_helper"
require "wardrik/minitest"

class SubscriberDeletion < Wardrik::Policy
  def execute(subscriber_ids:, **)
    deny "#{context.name} deletes at most 1,000 subscribers at once." if subscriber_ids.size > 1_000
    return if subscriber_ids.size < 2

    confirm "You are about to delete #{subscriber_ids.size} subscribers. Are you sure?", phrase: "DO IT!"
  end
end

class PolicyTest < Minitest::Test
  include Helpers

  def offered(client) = client.instance_variable_get(:@worker).tools

  def dispatch(offers, arguments, policy: "subscriber_deletion")
    tools = offers.to_h { |offer| [offer.name, offer] }
    message = {"jsonrpc" => "2.0", "id" => 1, "method" => "tools/call",
               "params" => {"name" => policy, "arguments" => arguments, "_meta" => {"tool" => "crm/delete_subscriber"}}}
    Wardrik::Worker::Dispatcher.new("shop", -> { tools }).handle(message)["result"]
  end

  def test_lists_the_patterns_it_decides_in_its_meta
    offers = offered(client.with_policies("crm/delete_*" => SubscriberDeletion, "crm/unsubscribe_*" => SubscriberDeletion))

    assert_equal %w[subscriber_deletion], offers.keys
    assert_equal({"policy" => %w[crm/delete_* crm/unsubscribe_*]}, offers["subscriber_deletion"].describe["_meta"])
    assert_equal({"type" => "object"}, offers["subscriber_deletion"].describe["inputSchema"])
  end

  def test_is_never_offered_as_a_tool
    refute_includes Wardrik::Tool.offerable, SubscriberDeletion
    refute_includes Wardrik::Tool.offerable, Wardrik::Policy
  end

  def test_the_configured_client_serves_the_configured_policies
    Wardrik.configure do |config|
      config.url = "http://wdk_test@wardrik.test"
      config.tools = []
      config.policies = {"crm/delete_*" => SubscriberDeletion}
    end
    worker = Wardrik.client.instance_variable_get(:@worker)
    worker.define_singleton_method(:work) { |**| nil }

    Wardrik.client.work

    assert_equal %w[subscriber_deletion], worker.tool_names
  ensure
    Wardrik.configure do |config|
      config.tools = nil
      config.policies = nil
    end
  end

  def test_sets_the_message_and_the_phrase_of_the_ask
    offers = offered(client.with_policies("crm/delete_*" => SubscriberDeletion)).values

    result = dispatch(offers, {"subscriber_ids" => [1, 2, 3, 4], "list" => "news"})

    assert result["isError"]
    assert_equal({"confirmation" => "You are about to delete 4 subscribers. Are you sure?", "phrase" => "DO IT!"}, result["_meta"])
  end

  def test_refuses_a_call_or_keeps_the_ask
    offers = offered(client.with_policies("crm/delete_*" => SubscriberDeletion)).values

    refused = dispatch(offers, {"subscriber_ids" => (1..1_001).to_a})
    kept = dispatch(offers, {"subscriber_ids" => [1]})

    assert refused["isError"]
    assert_equal "crm/delete_subscriber deletes at most 1,000 subscribers at once.", refused.dig("content", 0, "text")
    refute kept["isError"]
    assert_nil kept["_meta"]
  end

  def test_a_policy_without_an_execute_keeps_every_ask
    plain = Class.new(Wardrik::Policy) { def self.name = "PlainPolicy" }

    offers = Wardrik::Policy.bind("crm/*" => plain).map { |each| Wardrik::ToolOffer.new(each) }

    result = dispatch(offers, {"anything" => 1}, policy: "plain_policy")

    refute result["isError"]
  end

  def test_tests_a_policy_with_the_held_call_and_its_phrase
    outcome = assert_confirms SubscriberDeletion, /4 subscribers/, phrase: "DO IT!", context: {name: "crm/delete_subscriber"}, subscriber_ids: [1, 2, 3, 4]

    assert_equal "DO IT!", outcome.phrase
    assert_denies SubscriberDeletion, %r{crm/delete_subscriber deletes}, context: {name: "crm/delete_subscriber"}, subscriber_ids: (1..1_001).to_a
  end
end
