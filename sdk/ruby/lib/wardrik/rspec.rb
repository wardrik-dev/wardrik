# frozen_string_literal: true

require "rspec/expectations"
require "wardrik/testing"

module Wardrik
  # Matchers for tools, added to every RSpec example group by `require "wardrik/rspec"`, with
  # Wardrik::Testing#call_tool.
  #
  #   expect(RefundTool).to confirm_call(order_id: "A1", amount: 600).with_text(/Refund \$600/)
  #   expect(WipeTool).to confirm_call(account: "A1").with_phrase("DELETE")
  #   expect(RefundTool).to deny_call(order_id: "A1", amount: 6_000).with_reason(/aren't allowed/)
  #   expect(call_tool(RefundTool, confirmed: true, order_id: "A1", amount: 600)).to succeed_with(refunded: "A1")
  #
  # `confirm_call` and `deny_call` take a tool class and the call's arguments, or a
  # Wardrik::Outcome with no arguments.
  module RSpec
    # The matchers.
    module Matchers
      # Matches a call that asks a person to confirm it.
      #
      # @return [Wardrik::RSpec::Matchers::OutcomeMatcher]
      def confirm_call(**arguments) = OutcomeMatcher.new(:confirm, :message, arguments, self)

      # Matches a call that the tool denies.
      #
      # @return [Wardrik::RSpec::Matchers::OutcomeMatcher]
      def deny_call(**arguments) = OutcomeMatcher.new(:denied, :reason, arguments, self)

      # Matches an outcome whose value matches `value`, which can be a composed matcher.
      #
      # @return [Wardrik::RSpec::Matchers::OutcomeMatcher]
      def succeed_with(value = nil, **fields)
        OutcomeMatcher.new(:ok, :value, {}, self).with_value(fields.empty? ? value : fields)
      end

      # Matches a Wardrik::Outcome of one status, after calling a tool class when the subject is one.
      class OutcomeMatcher
        include ::RSpec::Matchers::Composable

        # @api private
        def initialize(status, field, arguments, example)
          @status = status
          @field = field
          @arguments = arguments
          @example = example
          @context = {}
          @confirmed = false
          @expected = nil
          @phrase = nil
        end

        # Also matches the confirmation's message. A String matches a part of it.
        #
        # @param text [Regexp, String]
        # @return [self]
        def with_text(text) = with_value(text)

        # Also matches the phrase that the person must type to approve the call.
        #
        # @param phrase [String]
        # @return [self]
        def with_phrase(phrase)
          @phrase = phrase
          self
        end

        # Also matches the denial's reason. A String matches a part of it.
        #
        # @param reason [Regexp, String]
        # @return [self]
        def with_reason(reason) = with_value(reason)

        # Sets what the deployment would set on the call, such as `user:` and `metadata:`.
        #
        # @return [self]
        def with_context(**context)
          @context = context
          self
        end

        # Calls the tool as it runs after a person confirms it.
        #
        # @return [self]
        def when_confirmed
          @confirmed = true
          self
        end

        # @api private
        def with_value(expected)
          @expected = expected
          self
        end

        # @api private
        def matches?(subject)
          @outcome = subject.is_a?(Outcome) ? subject : @example.call_tool(subject, confirmed: @confirmed, context: @context, **@arguments)
          @outcome.status == @status && (@expected.nil? || values_match?(expected_text, @outcome.public_send(@field))) &&
            (@phrase.nil? || @outcome.phrase == @phrase)
        end

        # @api private
        def failure_message = "expected the call to come to #{describe_expected}, but it came to #{@outcome.inspect}"

        # @api private
        def failure_message_when_negated = "expected the call not to come to #{describe_expected}"

        # @api private
        def description = "come to #{describe_expected}"

        private

        def expected_text
          (@expected.is_a?(String) && @field != :value) ? Regexp.new(Regexp.escape(@expected)) : @expected
        end

        def describe_expected
          described = @expected.nil? ? @status.to_s : "#{@status} #{::RSpec::Support::ObjectFormatter.format(@expected)}"
          @phrase.nil? ? described : "#{described} with the phrase #{@phrase.inspect}"
        end
      end
    end
  end
end

if RSpec.respond_to?(:configure)
  RSpec.configure do |config|
    config.include Wardrik::Testing
    config.include Wardrik::RSpec::Matchers
  end
end
