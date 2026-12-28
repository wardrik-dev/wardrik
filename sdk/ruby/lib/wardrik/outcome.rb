# frozen_string_literal: true

module Wardrik
  # What a tool's call came to: a value, a denial, a confirmation the call waits for, or a failure.
  # Wardrik::Testing#call_tool returns one.
  #
  #   outcome = call_tool(RefundTool, order_id: "A1", amount: 600)
  #   outcome.confirm?  # => true
  #   outcome.message        # => "Refund $600 on A1?"
  class Outcome
    # @return [Symbol] `:ok`, `:denied`, `:confirm` or `:failed`
    attr_reader :status

    # @return [Object] what `execute` returned, for `:ok`
    attr_reader :value

    # @return [String, nil] why the tool denied the call, for `:denied`
    attr_reader :reason

    # @return [String, nil] what the person reads, for `:confirm`
    attr_reader :message

    # @return [String, nil] what the person types to approve the call, for a `:confirm` that asks
    #   for a phrase
    attr_reader :phrase

    # @return [String, nil] what the model reads, for `:failed`
    attr_reader :error

    # @return [Exception, nil] what the call raised, for a `:failed` that an exception caused
    attr_reader :exception

    # @return [Array<String>] the labels that the call put on its result with Tool#label, such as
    #   `["outside"]`
    attr_reader :labels

    # @api private
    def self.ok(value) = new(:ok, value:)

    # @api private
    def self.denied(reason) = new(:denied, reason:)

    # @api private
    def self.confirm(message, phrase: nil) = new(:confirm, message:, phrase:)

    # @api private
    def self.failed(error, exception: nil) = new(:failed, error:, exception:)

    # @api private
    def initialize(status, value: nil, reason: nil, message: nil, phrase: nil, error: nil, exception: nil, labels: [])
      @status = status
      @value = value
      @reason = reason
      @message = message
      @phrase = phrase
      @error = error
      @exception = exception
      @labels = labels.dup.freeze
      freeze
    end

    # Returns the outcome with `labels`.
    #
    # @api private
    def label(labels)
      self.class.new(status, value:, reason:, message:, phrase:, error:, exception:, labels:)
    end

    # @return [Boolean] whether the call returned a value
    def ok? = status == :ok

    # @return [Boolean] whether the tool denied the call
    def denied? = status == :denied

    # @return [Boolean] whether the call waits for a person to confirm it
    def confirm? = status == :confirm

    # @return [Boolean] whether the call failed
    def failed? = status == :failed

    # @return [String]
    def inspect
      detail = {ok: value, denied: reason, confirm: message, failed: error}.fetch(status)
      "#<Wardrik::Outcome #{status} #{detail.inspect}>"
    end

    # MCP's `CallToolResult` for the outcome. A confirmation is also an error, so a server that
    # doesn't read `_meta.confirmation` fails the call instead of carrying on. A confirmation that
    # asks for a phrase carries it in `_meta.phrase`.
    #
    # @api private
    def to_result(tool_call)
      result = case status
      when :ok then Result.encode(value)
      when :denied then Result.failure(reason)
      when :failed then Result.failure(error)
      when :confirm then Result.failure(message).merge("_meta" => {"confirmation" => message, "phrase" => phrase}.compact)
      end
      Result.measure(result, tool_call)
    end
  end
end
