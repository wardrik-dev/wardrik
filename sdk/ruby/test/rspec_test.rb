# frozen_string_literal: true

require "test_helper"
require "wardrik/rspec"

class RSpecTest < Minitest::Test
  include RSpec::Matchers
  include Wardrik::Testing
  include Wardrik::RSpec::Matchers

  class RefundTool < Wardrik::Tool
    description "Refunds an order"
    before_execute :check_limits

    def execute(order_id:, amount:) = {refunded: order_id, account: context.metadata[:account]}

    private

    def check_limits
      deny "Refunds over $5,000 aren't allowed." if arguments[:amount] > 5_000
      confirm "Refund $#{arguments[:amount]} on #{arguments[:order_id]}?" if arguments[:amount] > 500
    end
  end

  def test_matches_a_confirmation_with_its_text
    expect(RefundTool).to confirm_call(order_id: "A1", amount: 600).with_text(/Refund \$600/)
    expect(RefundTool).to confirm_call(order_id: "A1", amount: 600).with_text("on A1")
    expect(RefundTool).not_to confirm_call(order_id: "A1", amount: 20)
  end

  def test_matches_the_phrase_a_confirmation_asks_for
    wipe = Class.new(Wardrik::Tool) do
      def self.name = "WipeTool"
      description "Wipes an account"

      def execute(account:)
        confirm "Wipe #{account}? This can't be undone.", phrase: "WIPE"
      end
    end

    expect(wipe).to confirm_call(account: "A1").with_phrase("WIPE")
    expect(wipe).not_to confirm_call(account: "A1").with_phrase("DELETE")
    expect(RefundTool).not_to confirm_call(order_id: "A1", amount: 600).with_phrase("WIPE")
  end

  def test_matches_a_denial_with_its_reason
    expect(RefundTool).to deny_call(order_id: "A1", amount: 6_000).with_reason(/aren't allowed/)
    expect(call_tool(RefundTool, order_id: "A1", amount: 6_000)).to deny_call
  end

  def test_matches_a_value_once_confirmed
    outcome = call_tool(RefundTool, confirmed: true, context: {metadata: {account: 7}}, order_id: "A1", amount: 600)

    expect(outcome).to succeed_with(refunded: "A1", account: 7)
    expect(outcome).to succeed_with(a_hash_including(refunded: "A1"))
    expect(RefundTool).not_to confirm_call(order_id: "A1", amount: 600).when_confirmed
  end

  def test_says_what_the_call_came_to_when_it_fails
    error = assert_raises(RSpec::Expectations::ExpectationNotMetError) do
      expect(RefundTool).to deny_call(order_id: "A1", amount: 600)
    end

    assert_match(/came to #<Wardrik::Outcome confirm "Refund \$600 on A1\?">/, error.message)
  end
end
