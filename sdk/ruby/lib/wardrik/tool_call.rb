# frozen_string_literal: true

module Wardrik
  # One call of a tool: what the model asked for, and what the server says about it. The model
  # doesn't see it.
  #
  # Inside a Wardrik::Tool, read it with #context, or take it as the `tool_call:` keyword of
  # `execute`. A block given to Client#tool takes it as `context:`.
  class ToolCall
    # @return [String, nil] the call's ID. The server keeps it when it runs the call again, so it is
    #   also the call's idempotency key.
    attr_reader :id

    # @return [String] the tool's name
    attr_reader :name

    # @return [Hash{String => Object}] the arguments the model gave
    attr_reader :arguments

    # @return [String, nil] the calling agent's ID. The server sets it, never the model.
    attr_reader :agent

    # @return [String, nil] the run that the call is part of
    attr_reader :run

    # @return [Float, nil] the call's cost in US dollars, the sum of every #cost report
    attr_reader :cost_usd

    # @param id [String, nil]
    # @param name [String]
    # @param arguments [Hash]
    # @param agent [String, nil]
    # @param run [String, nil]
    def initialize(id: nil, name: nil, arguments: {}, agent: nil, run: nil)
      @id = id
      @name = name
      @arguments = arguments
      @agent = agent
      @run = run
      @cancelled = false
      @cost_usd = nil
    end

    # @return [String, nil] the same as #id. Pass it to whatever the tool changes, so a call that
    #   runs again has no further effect.
    def idempotency_key = id

    # Reports what the call cost, in US dollars. Each report adds to the call's total, and the
    # total counts toward the agent's budget.
    #
    # @param usd [Numeric] at least 0
    # @return [Float] the call's total so far
    # @raise [ArgumentError] for an amount that is negative or isn't finite
    def cost(usd)
      raise ArgumentError, "A cost is a number of US dollars, at least 0, not #{usd.inspect}." unless usd.is_a?(Numeric) && usd.finite? && usd >= 0

      @cost_usd = (@cost_usd || 0.0) + usd
    end

    # Says whether the server stopped waiting for the call. A long tool can check it and stop.
    #
    # @return [Boolean]
    def cancelled? = @cancelled

    # @api private
    def cancel
      @cancelled = true
    end
  end

  # The call object a block given to Client#tool takes as `context:`.
  ToolContext = ToolCall

  # Turns what a tool returns into MCP's `CallToolResult`.
  #
  # @api private
  module Result
    module_function

    def build(value, tool_call)
      result = encode(value)
      tool_call.cost_usd ? result.merge("_meta" => {"costUsd" => tool_call.cost_usd}) : result
    end

    def failure(message)
      {"isError" => true, "content" => [{"type" => "text", "text" => message}]}
    end

    def encode(value)
      case value
      when nil then {"content" => []}
      when String then text(value)
      when Hash, Array then structured(JSON.parse(JSON.generate(value)))
      else text(value.to_s)
      end
    end

    def structured(plain)
      result = text(JSON.generate(plain))
      plain.is_a?(Hash) ? result.merge("structuredContent" => plain) : result
    end

    def text(value) = {"content" => [{"type" => "text", "text" => value}]}
  end
end
