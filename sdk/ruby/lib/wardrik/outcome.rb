# frozen_string_literal: true

module Wardrik
  # What a tool's call came to: a value, a denial, a confirmation the call waits for, or a failure.
  # Wardrik::Testing#call_tool returns one.
  #
  #   outcome = call_tool(RefundTool, order_id: "A1", amount: 600)
  #   outcome.confirmation?  # => true
  #   outcome.message        # => "Refund $600 on A1?"
  class Outcome
    # @return [Symbol] `:ok`, `:denied`, `:confirmation` or `:failure`
    attr_reader :status

    # @return [Object] what `execute` returned, for `:ok`
    attr_reader :value

    # @return [String, nil] why the tool denied the call, for `:denied`
    attr_reader :reason

    # @return [String, nil] what the person reads, for `:confirmation`
    attr_reader :message

    # @return [String, nil] what the model reads, for `:failure`
    attr_reader :error

    # @return [Exception, nil] what the call raised, for a `:failure` that an exception caused
    attr_reader :exception

    # @api private
    def self.ok(value) = new(:ok, value:)

    # @api private
    def self.denied(reason) = new(:denied, reason:)

    # @api private
    def self.confirmation(message) = new(:confirmation, message:)

    # @api private
    def self.failure(error, exception: nil) = new(:failure, error:, exception:)

    # @api private
    def initialize(status, value: nil, reason: nil, message: nil, error: nil, exception: nil)
      @status = status
      @value = value
      @reason = reason
      @message = message
      @error = error
      @exception = exception
      freeze
    end

    # @return [Boolean] whether the call returned a value
    def ok? = status == :ok

    # @return [Boolean] whether the tool denied the call
    def denied? = status == :denied

    # @return [Boolean] whether the call waits for a person to confirm it
    def confirmation? = status == :confirmation

    # @return [Boolean] whether the call failed
    def failure? = status == :failure

    # @return [String]
    def inspect
      detail = {ok: value, denied: reason, confirmation: message, failure: error}.fetch(status)
      "#<Wardrik::Outcome #{status} #{detail.inspect}>"
    end

    # MCP's `CallToolResult` for the outcome. A confirmation is also an error, so a server that
    # doesn't read `_meta.confirmation` fails the call instead of carrying on.
    #
    # @api private
    def to_result(tool_call)
      result = case status
      when :ok then Result.encode(value)
      when :denied then Result.failure(reason)
      when :failure then Result.failure(error)
      when :confirmation then Result.failure(message).merge("_meta" => {"confirmation" => message})
      end
      Result.measure(result, tool_call)
    end
  end
end
