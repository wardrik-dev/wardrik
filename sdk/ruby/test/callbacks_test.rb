# frozen_string_literal: true

require "test_helper"
require "wardrik/minitest"
require "active_support"
require "active_support/concern"
require "active_support/notifications"

class CallbacksTest < Minitest::Test
  class RefundTool < Wardrik::Tool
    description "Refunds an order"
    before_execute :check_limits
    after_execute { record("after") }

    def execute(order_id:, amount:)
      record("execute")
      {refunded: order_id, amount:, call: context.id}
    end

    def log = @log ||= []

    private

    def record(step) = log << step

    def check_limits
      deny "Refunds over $5,000 aren't allowed." if arguments[:amount] > 5_000
      confirm "Refund $#{arguments[:amount]} on #{arguments[:order_id]}?" if arguments[:amount] > 500
    end
  end

  class Ordered < Wardrik::Tool
    description "Records the order its hooks run in"
    before_execute { log << "before 1" }
    around_execute :wrap
    after_execute { log << "after 1" }
    before_execute { log << "before 2" }
    after_execute { log << "after 2" }

    def execute
      log << "execute"
    end

    def log = @log ||= []

    private

    def wrap
      log << "around in"
      yield
      log << "around out"
    end
  end

  class Conditional < Wardrik::Tool
    description "Denies calls for a closed account"
    before_execute :refuse, if: :closed?, unless: -> { arguments[:force] }

    def execute(account:, force: false) = "ran for #{account}"

    private

    def closed? = arguments[:account] == "closed"

    def refuse = deny("The account is closed.")
  end

  class Aborting < Wardrik::Tool
    description "Throws :abort"
    before_execute { throw :abort }

    def execute = "ran"
  end

  class Swallowing < Wardrik::Tool
    description "An around hook that doesn't yield"
    around_execute { |_tool, _call| nil }

    def execute = "ran"
  end

  class Rescuing < Wardrik::Tool
    description "Rescues an error from a hook"
    before_execute { raise ArgumentError, "bad" }
    rescue_from(ArgumentError) { |error| "rescued #{error.message}" }

    def execute = "ran"
  end

  class DenyInsideRescue < Wardrik::Tool
    description "Denies inside a tool that rescues every error"
    rescue_from(StandardError) { |_error| "rescued" }

    def execute = deny("No.")
  end

  module Audited
    extend ActiveSupport::Concern

    included do
      before_execute :audit
    end

    def audited = @audited ||= []

    private

    def audit = audited << context.id
  end

  class AuditedTool < Wardrik::Tool
    include Audited

    description "Includes a concern"

    def execute = "ran"
  end

  class Unaudited < AuditedTool
    skip_before_execute :audit
  end

  class Approved < Wardrik::Tool
    description "Requires approval above an amount"
    requires_approval { |amount:, **| amount > 500 }

    def execute(amount:) = "paid #{amount}"
  end

  include Wardrik::TestHelper

  def test_returns_a_value_when_nothing_stops_the_call
    outcome = call_tool(RefundTool, order_id: "A1", amount: 20)

    assert outcome.ok?
    assert_equal({refunded: "A1", amount: 20, call: "call_test"}, outcome.value)
  end

  def test_denies_from_a_before_hook_without_running_execute_or_after_hooks
    tool = RefundTool.new
    outcome = call_tool(tool, order_id: "A1", amount: 6_000)

    assert outcome.denied?
    assert_equal "Refunds over $5,000 aren't allowed.", outcome.reason
    assert_empty tool.log
  end

  def test_confirms_first_and_runs_once_confirmed
    tool = RefundTool.new
    assert_confirms tool, /Refund \$600 on A1/, order_id: "A1", amount: 600
    assert_empty tool.log

    outcome = call_tool(tool, confirmed: true, order_id: "A1", amount: 600)
    assert_equal "A1", outcome.value[:refunded]
    assert_equal %w[execute after], tool.log
  end

  def test_runs_hooks_in_the_order_active_job_runs_them
    tool = Ordered.new
    call_tool(tool)

    assert_equal ["before 1", "around in", "before 2", "execute", "after 2", "after 1", "around out"], tool.log
  end

  def test_takes_if_and_unless
    assert_denies Conditional, "The account is closed.", account: "closed"
    assert_equal "ran for closed", call_tool(Conditional, account: "closed", force: true).value
    assert_equal "ran for open", call_tool(Conditional, account: "open").value
  end

  def test_throw_abort_and_an_around_hook_that_does_not_yield_deny_the_call
    assert_denies Aborting, /refused the call/
    assert_denies Swallowing, /refused the call/
  end

  def test_rescue_from_covers_hooks_and_does_not_catch_a_denial
    assert_equal "rescued bad", call_tool(Rescuing).value
    assert_denies DenyInsideRescue, "No."
  end

  def test_a_concern_adds_hooks_and_a_subclass_skips_them
    tool = AuditedTool.new
    call_tool(tool, context: {id: "call_9"})
    assert_equal ["call_9"], tool.audited

    other = Unaudited.new
    call_tool(other)
    assert_empty other.audited
    assert_raises(ArgumentError) { Class.new(Wardrik::Tool) { skip_before_execute :missing } }
  end

  def test_a_subclass_inherits_hooks_without_changing_its_parent
    child = Class.new(RefundTool) { before_execute { deny "Child only." } }

    assert_denies child, "Child only.", order_id: "A1", amount: 1
    assert call_tool(RefundTool, order_id: "A1", amount: 1).ok?
  end

  def test_requires_approval_with_a_block_confirms_when_it_returns_true
    assert_confirms Approved, /\ARun .*approved\?\z/, amount: 600
    assert_equal "paid 20", call_tool(Approved, amount: 20).value
    assert_equal "paid 600", call_tool(Approved, confirmed: true, amount: 600).value
  end

  def test_the_context_carries_the_call_fields_and_frozen_metadata
    seen = nil
    tool = Class.new(Wardrik::Tool) do
      description "Reads its context"
      define_method(:execute) { seen = context }
    end
    call_tool(tool, context: {agent: "acme/support", conversation: "cnv_1", user: "acme/@ana", metadata: {"account" => {"id" => 7}}})

    assert_equal "acme/support", seen.agent
    assert_equal "cnv_1", seen.conversation
    assert_equal "acme/@ana", seen.user
    assert_equal({account: {id: 7}}, seen.metadata)
    assert seen.metadata.frozen?
    refute seen.confirmed?
    assert_equal "call_test", seen.to_h[:id]
  end

  def test_arguments_are_frozen_with_symbol_keys
    seen = nil
    tool = Class.new(Wardrik::Tool) do
      description "Reads its arguments"
      define_method(:execute) { |**| seen = arguments }
      parameter :order_id
    end
    call_tool(tool, "order_id" => "A1")

    assert_equal({order_id: "A1"}, seen)
    assert seen.frozen?
  end

  def test_answers_a_confirmation_as_an_error_with_its_message_in_meta
    result = RefundTool.new.answer({"order_id" => "A1", "amount" => 600}, Wardrik::ToolCall.new(id: "call_1"))

    assert result["isError"]
    assert_equal({"confirmation" => "Refund $600 on A1?"}, result["_meta"])
  end

  def test_answers_a_denial_as_an_error
    result = RefundTool.new.answer({"order_id" => "A1", "amount" => 6_000}, Wardrik::ToolCall.new(id: "call_1"))

    assert_equal({"isError" => true, "content" => [{"type" => "text", "text" => "Refunds over $5,000 aren't allowed."}]}, result)
  end

  def test_instruments_each_call_and_reports_an_uncaught_error
    failing = Class.new(Wardrik::Tool) do
      description "Fails"
      def execute = raise("Out of stock.")
    end
    events = []
    reported = []
    Wardrik.config.on_error = ->(error, context) { reported << [error.message, context.id] }
    subscriber = ActiveSupport::Notifications.subscribe("execute.wardrik") { |event| events << event.payload }

    RefundTool.new.answer({"order_id" => "A1", "amount" => 600}, Wardrik::ToolCall.new(id: "call_1"))
    result = failing.new.answer({}, Wardrik::ToolCall.new(id: "call_2"))

    assert_equal [:confirmation, :failure], events.map { |payload| payload[:outcome] }
    assert_equal %w[call_1 call_2], events.map { |payload| payload[:context].id }
    assert_equal ["RuntimeError", "Out of stock."], events.last[:exception]
    assert_equal [["Out of stock.", "call_2"]], reported
    assert_equal "Out of stock.", result["content"][0]["text"]
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
    Wardrik.config.on_error = nil
  end

  def test_runs_each_call_inside_the_executor
    wrapped = []
    executor = Object.new
    executor.define_singleton_method(:wrap) do |&block|
      wrapped << :in
      block.call
    end
    Wardrik.config.executor = executor

    RefundTool.new.answer({"order_id" => "A1", "amount" => 1}, Wardrik::ToolCall.new(id: "call_1"))
    assert_equal [:in], wrapped
  ensure
    Wardrik.config.executor = nil
  end
end
