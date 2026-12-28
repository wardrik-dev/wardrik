# frozen_string_literal: true

require "wardrik"

module Wardrik
  # Calls a tool in a test without a connection. The call takes the same steps as a call from the
  # deployment. Its hooks and Tool.rescue_from handlers run. An exception that no handler catches
  # reaches the test.
  #
  #   outcome = call_tool(RefundTool, order_id: "A1", amount: 600)
  #   outcome.confirm?  # => true
  #
  #   outcome = call_tool(RefundTool, confirmed: true, context: {metadata: {account_id: 7}}, order_id: "A1", amount: 600)
  #   outcome.value          # => {refunded: "A1"}
  #
  # `require "wardrik/minitest"` adds it, and assertions, to Minitest tests. `require "wardrik/rspec"`
  # adds it, and matchers, to RSpec examples.
  module Testing
    # Calls `tool` with `arguments`, and returns what the call came to.
    #
    # @param tool [Class, Wardrik::Tool] the tool class, or a tool
    # @param confirmed [Boolean] runs the call as it runs after a person approves its Tool#confirm
    # @param context [Hash] what the deployment would set on the call: `:id`, `:agent`,
    #   `:conversation`, `:run`, `:user` and `:metadata`. For a Wardrik::Policy, `:name` is the
    #   held call's name, such as `"crm/delete_subscriber"`.
    # @return [Wardrik::Outcome]
    def call_tool(tool, confirmed: false, context: {}, **arguments)
      instance = tool.is_a?(Class) ? tool.new : tool
      tool_call = ToolCall.new(id: "call_test", name: instance.name, arguments:, confirmed:, **context)
      instance.perform(arguments, tool_call)
    end
  end
end
