# frozen_string_literal: true

require "json"

module Wardrik
  # What a tool knows about one call. A tool's block gets it as `context:` when the block takes
  # that keyword. The model doesn't see it.
  class ToolContext
    # @return [String, nil] the calling agent's ID. The server sets it, never the model.
    attr_reader :agent

    # @return [String, nil] the run that the call is part of
    attr_reader :run

    # @return [String, nil] the same each time the server runs this call. Pass it to whatever the
    #   tool changes, so a call that runs again has no further effect.
    attr_reader :idempotency_key

    # @return [Float, nil] the call's cost in US dollars, the sum of every #cost report
    attr_reader :cost_usd

    # @api private
    def initialize(agent:, run:, idempotency_key:)
      @agent = agent
      @run = run
      @idempotency_key = idempotency_key
      @cancelled = false
      @cost_usd = nil
    end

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
    def cancelled?
      @cancelled
    end

    # @api private
    def cancel
      @cancelled = true
    end
  end

  # A block that agents call, and how agents see it.
  #
  # @api private
  class Tool
    NAME = /\A[A-Za-z0-9_-]{1,55}\z/

    attr_reader :name

    def initialize(name, description:, input:, title:, read_only:, idempotent:, timeout:, max_result_bytes:, block:)
      raise ArgumentError, "A tool's name has 1 to 55 letters, digits, _ and -, not #{name.inspect}." unless NAME.match?(name.to_s)
      raise ArgumentError, "The tool #{name} needs a block." unless block

      @name = name.to_s
      @block = block
      @input = input.to_h { |key, schema| [key.to_s, schema] }
      @required = read_required(block)
      @takes_context = block.parameters.any? { |kind, param| param == :context && %i[key keyreq].include?(kind) }
      @description = build_description(description, title, read_only, idempotent, timeout, max_result_bytes)
    end

    # The tool as MCP's `tools/list` gives it.
    def describe
      @description
    end

    # Runs the block, and returns MCP's `CallToolResult`. A failed call is a result too.
    def call(arguments, context)
      problems = check(arguments)
      result = problems.empty? ? build_result(run(arguments, context)) : build_failure(problems.join("\n"))
      context.cost_usd ? result.merge("_meta" => {"costUsd" => context.cost_usd}) : result
    rescue => e
      build_failure(e.message.empty? ? e.class.name : e.message)
    end

    private

    def read_required(block)
      names = block.parameters.filter_map { |kind, param| param.to_s if kind == :keyreq }
      names - ["context"]
    end

    def build_description(description, title, read_only, idempotent, timeout, max_result_bytes)
      limits = {"timeoutMs" => timeout && (timeout * 1000).round, "maxResultBytes" => max_result_bytes}.compact
      schema = {"type" => "object", "properties" => @input, "required" => @required, "additionalProperties" => false}
      {
        "name" => @name,
        "title" => title,
        "description" => description,
        "inputSchema" => schema,
        "annotations" => {"readOnlyHint" => read_only, "idempotentHint" => idempotent},
        "_meta" => limits.empty? ? nil : limits
      }.compact
    end

    def check(arguments)
      missing = (@required - arguments.keys).map { |key| "#{key}: Field required" }
      unknown = (arguments.keys - @input.keys).map { |key| "#{key}: Extra inputs are not permitted" }
      missing + unknown
    end

    def run(arguments, context)
      given = arguments.to_h { |key, value| [key.to_sym, value] }
      given[:context] = context if @takes_context
      @block.call(**given)
    end

    def build_result(value)
      return {"content" => []} if value.nil?
      return {"content" => [{"type" => "text", "text" => value}]} if value.is_a?(String)

      plain = JSON.parse(JSON.generate(value))
      result = {"content" => [{"type" => "text", "text" => JSON.generate(plain)}]}
      plain.is_a?(Hash) ? result.merge("structuredContent" => plain) : result
    end

    def build_failure(message)
      {"isError" => true, "content" => [{"type" => "text", "text" => message}]}
    end
  end
end
