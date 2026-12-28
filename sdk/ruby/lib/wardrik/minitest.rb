# frozen_string_literal: true

require "minitest"
require "wardrik/testing"

module Wardrik
  # Assertions for tools, added to `Minitest::Test` and to `ActiveSupport::TestCase` by
  # `require "wardrik/minitest"`.
  #
  #   test "asks before a large refund" do
  #     assert_confirms RefundTool, /Refund \$600/, order_id: "A1", amount: 600
  #     assert_denies RefundTool, /aren't allowed/, order_id: "A1", amount: 6_000
  #     assert_equal({refunded: "A1"}, call_tool(RefundTool, confirmed: true, order_id: "A1", amount: 600).value)
  #   end
  module TestHelper
    include Testing

    # Asserts that a call to `tool` asks a person to confirm it, with a message that matches `text`
    # when it's given, and with `phrase` as the phrase the person types when it's given.
    #
    #   assert_confirms WipeTool, /can't be undone/, phrase: "DELETE", account: "A1"
    #
    # @param text [Regexp, String, nil]
    # @param phrase [String, nil]
    # @return [Wardrik::Outcome]
    def assert_confirms(tool, text = nil, phrase: nil, context: {}, **arguments)
      outcome = call_tool(tool, context:, **arguments)
      assert outcome.confirm?, "Expected the call to ask a person to confirm it, but it came to #{outcome.inspect}."
      assert_match text, outcome.message if text
      assert_equal phrase, outcome.phrase, "Expected the person to type #{phrase.inspect}." if phrase
      outcome
    end

    # Asserts that a call to `tool` is denied, with a reason that matches `reason` when it's given.
    #
    # @param reason [Regexp, String, nil]
    # @param confirmed [Boolean] runs the call as it runs after a person confirms it
    # @return [Wardrik::Outcome]
    def assert_denies(tool, reason = nil, confirmed: false, context: {}, **arguments)
      outcome = call_tool(tool, confirmed:, context:, **arguments)
      assert outcome.denied?, "Expected the call to be denied, but it came to #{outcome.inspect}."
      assert_match reason, outcome.reason if reason
      outcome
    end
  end
end

Minitest::Test.include(Wardrik::TestHelper)
ActiveSupport.on_load(:active_support_test_case) { include Wardrik::TestHelper } if defined?(ActiveSupport.on_load)
